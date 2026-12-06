"""为漫画站点提供共用的 HTTP、浏览器、链接解析和下载流程。"""

from __future__ import annotations

import os
import re
import time
from collections.abc import Callable, Iterable, Iterator
from contextlib import contextmanager
from functools import cached_property
from typing import TYPE_CHECKING, Any, TypeVar
from urllib.parse import unquote, urljoin, urlsplit

import requests
from playwright.sync_api import TimeoutError as PlaywrightTimeoutError, sync_playwright
from requests.utils import get_environ_proxies, select_proxy

from .. import config, db
from ..models import ChapterInfo, ComicDetail, ComicInfo
from util.common import (
    OperationTimeoutError,
    create_http_session,
    download_pages_atomic,
    get_random_headers,
    random_sleep,
    require_public_url,
    run_with_timeout,
)

if TYPE_CHECKING:
    from lxml.etree import _Element
    from playwright.sync_api import Page, Route

_T = TypeVar("_T")
_BROWSER_PAGE_TIMEOUT_MS = 60000
_CHAPTER_SCROLL_ROUNDS = 60
_PLAYWRIGHT_OPERATION_TIMEOUT_SEC = 300

_CHAPTER_IMAGE_SELECT_JS = """
els => els.map(el => {
  const img = el.querySelector('img');
  return el.getAttribute('data-original')
    || el.getAttribute('data-src')
    || el.getAttribute('data-echo')
    || (img && (img.getAttribute('src')
      || img.getAttribute('data-src')
      || img.getAttribute('data-original')
      || img.getAttribute('data-echo')));
}).filter(Boolean)
"""


class BaseAdapter:
    """统一站点线路、会话、重试与下载，由子类实现搜索和页面解析。"""

    IMAGE_EXTENSION_PATTERN = r"\.(?:webp|jpg|jpeg|png)"

    # 站点元信息（子类覆盖）
    code: str = "base"
    name: str = "Base"
    base_url: str = ""

    # 稳定性配置（.env 提供默认值，子类可覆盖）
    page_timeout_sec: int = config.PAGE_TIMEOUT_SEC
    img_timeout_sec: int = config.IMG_TIMEOUT_SEC
    image_retry_times: int = config.IMAGE_RETRY_TIMES
    chapter_retry_times: int = config.CHAPTER_RETRY_TIMES
    max_workers: int = config.COMIX_MAX_WORKERS
    # 章节图片总数是否必须完整（True=缺图即失败重试，False=警告后继续）
    strict_expected_total: bool = True

    def search(self, name: str) -> list[ComicInfo]:
        """搜索站点并返回漫画候选。"""
        raise NotImplementedError(f"{self.code} 未实现 search()")

    def get_chapters(self, detail_url: str) -> ComicDetail:
        """读取详情页的漫画信息和章节列表。"""
        raise NotImplementedError(f"{self.code} 未实现 get_chapters()")

    def _fetch_chapter_image_urls(self, chapter_url: str) -> tuple[list[str], int]:
        """提取章节图片链接和预期页数。"""
        raise NotImplementedError(f"{self.code} 未实现 _fetch_chapter_image_urls()")

    def download_chapter(self, chapter: ChapterInfo, save_dir: str) -> list[dict]:
        """以原子临时目录流程下载单章图片，返回可供 comic_images 入库的元数据列表。"""
        with self.session() as session:
            return download_pages_atomic(
                save_dir=save_dir,
                chapter_url=chapter.url,
                fetch_image_urls=self._fetch_chapter_image_urls,
                session=session,
                img_timeout_sec=self.img_timeout_sec,
                image_retry_times=self.image_retry_times,
                strict_expected_total=self.strict_expected_total,
            )

    @cached_property
    def proxy(self) -> str | None:
        """从 COMIX_<CODE>_ROUTE 解析站点代理，直连时返回 None。"""
        key = f"COMIX_{self.code.upper()}_ROUTE"
        value = os.getenv(key, "system").strip()
        if value.lower() in ("", "system"):
            value = select_proxy(self.base_url, get_environ_proxies(self.base_url)) or "direct"
        if value.lower() == "direct":
            return None
        parsed = urlsplit(value)
        if parsed.scheme not in ("http", "https") or not parsed.hostname:
            raise ValueError(f"{key} 需设为 system、direct 或 HTTP(S) 代理地址")
        return value

    def session(self) -> requests.Session:
        """创建带 SSRF 校验、重试与站点代理配置的 HTTP 会话。"""
        return create_http_session(self.proxy)

    @contextmanager
    def open_browser_page(
        self, chapter_url: str, timeout_ms: int = _BROWSER_PAGE_TIMEOUT_MS
    ) -> Iterator[Page]:
        """在沙箱 Chromium 中打开公开章节页，校验请求地址并在退出时关闭浏览器。"""
        require_public_url(chapter_url)
        options: dict[str, Any] = {"headless": True, "chromium_sandbox": True}
        if self.proxy:
            proxy = urlsplit(self.proxy)
            server = proxy.netloc.rsplit("@", 1)[-1]
            options["proxy"] = {"server": f"{proxy.scheme}://{server}"}
            if proxy.username is not None:
                options["proxy"]["username"] = unquote(proxy.username)
                options["proxy"]["password"] = unquote(proxy.password or "")
        else:
            options["args"] = ["--no-proxy-server"]

        def allow_public(route: Route) -> None:
            try:
                require_public_url(route.request.url)
            except (ValueError, requests.RequestException):
                route.abort()
            else:
                route.continue_()

        with sync_playwright() as playwright:
            browser = playwright.chromium.launch(**options)
            try:
                context = browser.new_context(service_workers="block")
                context.route("http*://**/*", allow_public)
                page = context.new_page()
                response = page.goto(chapter_url, wait_until="domcontentloaded", timeout=timeout_ms)
                if response is None or not response.ok:
                    status = response.status if response else "无响应"
                    raise RuntimeError(f"{self.code} 章节页请求失败（{status}）")
                require_public_url(page.url)
                yield page
            finally:
                browser.close()

    def headers(self, referer: str = "") -> dict[str, str]:
        """生成随机浏览器请求头（可附带 Referer）。"""
        h = get_random_headers()
        if referer:
            h["Referer"] = referer
        return h

    def get(
        self,
        url: str,
        timeout: int | None = None,
        referer: str = "",
        **kw: Any,
    ) -> requests.Response:
        """用站点会话发起 GET 并校验状态码，默认使用页面超时。"""
        try:
            with self.session() as session:
                resp = session.get(
                    url, headers=self.headers(referer),
                    timeout=timeout or self.page_timeout_sec, **kw,
                )
                resp.raise_for_status()
                return resp
        except requests.RequestException as exc:
            raise RuntimeError(f"{self.code} 页面请求失败: {exc}") from exc

    def sleep(self) -> None:
        """在连续请求之间随机短暂停顿。"""
        random_sleep(1.0, 0.8)

    def collect_search_candidates(
        self,
        links: Iterable[_Element],
        detail_pattern: re.Pattern[str],
        detail_path: str,
        read_title: Callable[[_Element], str],
    ) -> list[ComicInfo]:
        """按页面顺序收集有标题的详情链接，同一漫画保留首条有效候选。"""
        candidates: list[ComicInfo] = []
        seen: set[str] = set()
        for link in links:
            match = detail_pattern.search(link.get("href", ""))
            if not match:
                continue
            site_comic_id = match.group(1)
            if site_comic_id in seen:
                continue
            title = read_title(link)
            if not title:
                continue
            seen.add(site_comic_id)
            candidates.append(ComicInfo(
                title=title,
                detail_url=urljoin(self.base_url, detail_path.format(site_comic_id)),
                site_comic_id=site_comic_id,
            ))
        return candidates

    @staticmethod
    def extract_detail_id(detail_url: str, detail_pattern: re.Pattern[str]) -> str:
        """从详情 URL 的路径提取站内漫画标识。"""
        match = detail_pattern.search(urlsplit(detail_url).path)
        if not match:
            raise RuntimeError("详情页链接格式不正确，无法提取漫画标识")
        return match.group(1)

    def normalize_match(self, candidates: list[ComicInfo], name: str) -> list[ComicInfo]:
        """给搜索候选标注命中方式：标题完全一致为 exact，否则 fuzzy。"""
        target = db.normalize_title(name)
        for c in candidates:
            c.match = "exact" if db.normalize_title(c.title) == target else "fuzzy"
        return candidates

    def retry_chapter(
        self,
        attempt: Callable[[], _T],
        *,
        fatal_errors: tuple[type[BaseException], ...] = (),
    ) -> _T:
        """按 chapter_retry_times 重试章节抓取，仅在仍有剩余重试机会时退避等待。"""
        attempts = max(1, self.chapter_retry_times)
        last_error: Exception | None = None
        for i in range(attempts):
            try:
                return attempt()
            except fatal_errors:
                raise
            except Exception as exc:
                last_error = exc
                if i + 1 < attempts:
                    self.sleep()
        raise RuntimeError(f"章节页面抓取失败: {last_error}") from last_error

    def run_playwright_chapter(
        self,
        attempt: Callable[[], tuple[list[str], int]],
        timeout_sec: int = _PLAYWRIGHT_OPERATION_TIMEOUT_SEC,
    ) -> tuple[list[str], int]:
        """带整体超时与重试执行 Playwright 章节抓取；驱动挂死时立即中止。"""
        def _guarded() -> tuple[list[str], int]:
            try:
                return run_with_timeout(attempt, timeout_sec)
            except PlaywrightTimeoutError as exc:
                raise RuntimeError(f"页面加载超时: {exc}") from exc

        return self.retry_chapter(_guarded, fatal_errors=(OperationTimeoutError,))

    def poll_window_params(
        self, page: Page, domain_key: str, fallback_domain: str = "", rounds: int = 30
    ) -> list[str]:
        """轮询页面解密后的 window.params.chapter_images 并补全域名。"""
        script = (
            f"() => {{ const o = window.params;"
            f" if (!o || !Array.isArray(o.chapter_images)) return null;"
            f" return {{list: o.chapter_images.slice(), domain: o.{domain_key}}}; }}"
        )
        params_data = None
        for _ in range(rounds):
            try:
                params_data = page.evaluate(script)
            except Exception:
                params_data = None
            if params_data and params_data.get("list"):
                break
            time.sleep(0.5)
        if not params_data or not params_data.get("list"):
            return []
        domain_val = params_data.get("domain")
        if isinstance(domain_val, list):
            domain_val = domain_val[0] if domain_val else ""
        domain = domain_val or fallback_domain
        return [
            u if u.startswith("http") else self.prefix_image_host(u, domain)
            for u in params_data["list"]
            if isinstance(u, str) and u.strip()
        ]

    def scroll_chapter_images(
        self,
        page: Page,
        *,
        rounds: int = _CHAPTER_SCROLL_ROUNDS,
        filter_url: Callable[[str], bool] | None = None,
        stop_check: Callable[[int, int, int], bool] | None = None,
    ) -> tuple[list[str], int]:
        """滚动采集 .chapter-images .chapter-image 内的图片链接。"""
        page.wait_for_selector(".chapter-images .chapter-image", timeout=20000)
        time.sleep(1)
        expected_total = page.eval_on_selector_all(
            ".chapter-images .chapter-image", "els => els.length"
        )
        img_urls: list[str] = []
        last_count = 0
        stable_rounds = 0
        for _ in range(rounds):
            fetched = page.eval_on_selector_all(
                ".chapter-images .chapter-image", _CHAPTER_IMAGE_SELECT_JS
            )
            cleaned = [u.strip() for u in fetched if isinstance(u, str) and u.strip()]
            cleaned = [
                u for u in cleaned
                if not u.startswith("data:") and (filter_url is None or filter_url(u))
            ]
            cleaned = list(dict.fromkeys(cleaned))
            stable_rounds = stable_rounds + 1 if len(cleaned) <= last_count else 0
            img_urls = cleaned
            last_count = len(img_urls)

            if stop_check is not None:
                if stop_check(len(img_urls), expected_total, stable_rounds):
                    break
            elif expected_total > 0:
                if len(img_urls) >= expected_total and stable_rounds >= 1:
                    break
            elif img_urls and stable_rounds >= 5:
                break
            page.mouse.wheel(0, 2200)
            time.sleep(0.6)
        return img_urls, expected_total

    # 封面候选 XPath（子类按站点结构覆盖；全部未命中时仅回退至 //img/@data-src）
    cover_xpaths: list[str] = [
        '//meta[@property="og:image"]/@content',
        '//*[contains(@class,"book-cover")]//img/@src',
        '//*[contains(@class,"detail-info-cover")]//img/@src',
        '//*[contains(@class,"cover")]//img/@src',
        '//*[contains(@class,"detail")]//img/@src',
    ]

    def extract_cover_url(self, root: Any, page_url: str) -> str:
        """按 cover_xpaths 从详情页 DOM 提取并绝对化站点封面 URL（cover_url）。

        跳过 data: 与 .svg 占位图；未命中时回退至 //img/@data-src，仍无则返回空串。
        客户端展示优先使用本地落盘的 cover_image，此处保留站点源封面地址。
        """
        for xp in self.cover_xpaths:
            for raw in root.xpath(xp):
                value = (raw or "").strip()
                if not value or value.startswith("data:"):
                    continue
                if value.endswith(".svg"):
                    continue
                return self._absolutize(value, page_url)
        # 回退：data-src 懒加载属性
        for raw in root.xpath("//img/@data-src"):
            value = (raw or "").strip()
            if value and not value.startswith("data:"):
                return self._absolutize(value, page_url)
        return ""

    def _absolutize(self, url: str, page_url: str) -> str:
        """以页面 URL 补全封面链接，省略协议的链接使用 HTTPS。"""
        if url.startswith("//"):
            return "https:" + url
        return urljoin(page_url or self.base_url, url)

    @staticmethod
    def prefix_image_host(image_path: str, image_host: str) -> str:
        """拼接图片域名和站点给出的相对路径，保留原路径内容。"""
        return f"{image_host.rstrip('/')}/{image_path.lstrip('/')}"
