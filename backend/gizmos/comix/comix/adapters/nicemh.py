"""奈斯漫画适配器（https://www.nicemh.com/）。

章节图片需浏览器执行解密脚本，使用 Playwright 读取 window.params.chapter_images
（images_hosts 为域名列表），失败时回退网络响应采集。搜索为服务端渲染。
"""

from __future__ import annotations

import re
from typing import TYPE_CHECKING
from urllib.parse import quote, urljoin

from lxml import etree

from ..models import ChapterInfo, ComicDetail, ComicInfo
from .base import BaseAdapter

if TYPE_CHECKING:
    from playwright.sync_api import Page

PAGE_TIMEOUT_MS = 60000
SCROLL_ROUNDS = 60
PLAYWRIGHT_OP_TIMEOUT_SEC = 300

# 详情页链接形如 /manhua/{slug}
_DETAIL_RE = re.compile(r"/manhua/([^/?#]+)")
_IMG_EXT_RE = re.compile(r"\.(?:webp|jpg|jpeg|png)(?:\?.*)?$", re.IGNORECASE)


def _is_comic_img(url: str) -> bool:
    return (
        not url.startswith(("data:", "blob:"))
        and "/scomic/" in url.lower()
        and bool(_IMG_EXT_RE.search(url))
    )


class NicemhAdapter(BaseAdapter):
    code = "nicemh"
    name = "奈斯漫画"
    base_url = "https://www.nicemh.com/"
    strict_expected_total = False  # 该站偶尔缺图，缺页仅警告不中断

    def search(self, name: str) -> list[ComicInfo]:
        url = f"{self.base_url}search?q={quote(name)}"
        root = etree.HTML(self.get(url).text)

        results: list[ComicInfo] = []
        seen: set[str] = set()
        for a in root.xpath("//a[@href]"):
            m = _DETAIL_RE.search(a.get("href", ""))
            if not m:
                continue
            slug = m.group(1)
            if slug in seen:
                continue
            txt = "".join(a.xpath(".//text()")).strip()
            if not txt:
                continue
            seen.add(slug)
            results.append(
                ComicInfo(
                    title=txt,
                    detail_url=urljoin(self.base_url, f"/manhua/{slug}"),
                    site_comic_id=slug,
                )
            )
        return self.normalize_match(results, name)

    def _extract_comic_slug(self, detail_url: str) -> str:
        match = _DETAIL_RE.search(detail_url)
        if not match:
            raise RuntimeError("详情页链接格式不正确，无法提取漫画标识")
        return match.group(1)

    def get_chapters(self, detail_url: str) -> ComicDetail:
        root = etree.HTML(self.get(detail_url).text)
        comic_slug = self._extract_comic_slug(detail_url)

        candidates = root.xpath(
            "//h2/text() | //h1/text() | //meta[@property='og:title']/@content | //title/text()"
        )
        comic_name = ""
        for raw in candidates:
            if not isinstance(raw, str):
                continue
            text = re.split(r"[-|_|｜]", re.sub(r"\s+", " ", raw.strip()))[0].strip()
            if text and text not in {"奈斯漫画", comic_slug}:
                comic_name = text
                break
        if not comic_name:
            raise RuntimeError("未能解析漫画名称，请检查页面结构是否变更")

        chapter_map: dict[int, ChapterInfo] = {}
        for a in root.xpath("//a[@href]"):
            href = a.get("href", "").strip()
            text = "".join(a.xpath(".//text()")).strip()
            m = re.search(r"/manhua/([^/]+)/([0-9]+)\.html$", href)
            if not m or m.group(1) != comic_slug:
                continue
            no = int(m.group(2))
            chapter_map.setdefault(
                no,
                ChapterInfo(
                    chapter_no=no,
                    title=text or f"第{no}话",
                    url=urljoin(self.base_url, href),
                ),
            )
        chapters = [chapter_map[no] for no in sorted(chapter_map)]
        if not chapters:
            raise RuntimeError("未解析到章节列表，请检查页面结构是否变更")

        comic = ComicInfo(
            title=comic_name,
            detail_url=detail_url,
            site_comic_id=comic_slug,
            cover_url=self.extract_cover_url(root, detail_url),
        )
        return ComicDetail(comic=comic, chapters=chapters)

    def _collect_image_urls(self, page: Page) -> tuple[list[str], int]:
        network_urls: list[str] = []
        page.on("response", lambda resp: network_urls.append(resp.url))

        img_urls, expected_total = self.scroll_chapter_images(
            page,
            rounds=SCROLL_ROUNDS,
            filter_url=_is_comic_img,
            stop_check=lambda count, exp, stable: (
                (count >= exp or stable >= 3) if exp > 0 else (count > 0 and stable >= 5)
            ),
        )

        # 网络响应采集的真实图片 URL 按页码排序，优先返回
        cleaned_net = [
            u for u in dict.fromkeys(network_urls) if isinstance(u, str) and _is_comic_img(u)
        ]

        def _page_key(u: str) -> int:
            m = re.search(r"/(\d+)\.(?:webp|jpg|jpeg|png)", u)
            return int(m.group(1)) if m else 10**9

        cleaned_net.sort(key=_page_key)
        if cleaned_net:
            return cleaned_net, len(cleaned_net)
        return img_urls, expected_total

    def _fetch_chapter_image_urls(self, chapter_url: str) -> tuple[list[str], int]:
        def _attempt() -> tuple[list[str], int]:
            with self.reader(chapter_url, PAGE_TIMEOUT_MS) as page:
                self.sleep()
                urls = self.poll_window_params(
                    page, "images_hosts", fallback_domain="https://s2.bzcdn.net"
                )
                if urls:
                    return urls, len(urls)
                img_urls, expected_total = self._collect_image_urls(page)
                if not img_urls:
                    raise RuntimeError("未提取到任何图片链接")
                return img_urls, expected_total

        return self.run_playwright_chapter(_attempt, PLAYWRIGHT_OP_TIMEOUT_SEC)
