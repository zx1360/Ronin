"""漫画鱼适配器（https://www.manhuayu88.com/）。

章节图片需浏览器执行解密脚本，使用 Playwright 读取 window.params.chapter_images，
失败时回退滚动采集。搜索为服务端渲染，纯 requests 即可。
"""

from __future__ import annotations

import re
from typing import TYPE_CHECKING
from urllib.parse import quote, urljoin, urlparse

from lxml import etree

from ..models import ChapterInfo, ComicDetail, ComicInfo
from .base import BaseAdapter

if TYPE_CHECKING:
    from playwright.sync_api import Page

PAGE_TIMEOUT_MS = 60000
SCROLL_ROUNDS = 60
PLAYWRIGHT_OP_TIMEOUT_SEC = 300

# 详情页链接形如 /8375（数字 id）
_DETAIL_RE = re.compile(r"/(\d+)/?$")


class ManhuayuAdapter(BaseAdapter):
    code = "manhuayu"
    name = "漫画鱼"
    base_url = "https://www.manhuayu88.com/"
    strict_expected_total = True
    # 详情页封面在 div.metas-image 内（站点 logo/占位图在前，必须精确选择）
    cover_xpaths = ['//div[contains(@class,"metas-image")]//img/@src']

    def search(self, name: str) -> list[ComicInfo]:
        url = f"{self.base_url}search/{quote(name)}/"
        root = etree.HTML(self.get(url).text)

        results: list[ComicInfo] = []
        seen: set[str] = set()
        for a in root.xpath("//a[@href]"):
            m = _DETAIL_RE.search(a.get("href", ""))
            if not m or len(m.group(1)) < 3:  # 排除翻页等短数字链接
                continue
            cid = m.group(1)
            if cid in seen:
                continue
            txt = "".join(a.xpath(".//text()")).strip()
            if not txt:
                continue
            seen.add(cid)
            results.append(
                ComicInfo(
                    title=txt,
                    detail_url=urljoin(self.base_url, f"/{cid}"),
                    site_comic_id=cid,
                )
            )
        return self.normalize_match(results, name)

    def get_chapters(self, detail_url: str) -> ComicDetail:
        root = etree.HTML(self.get(detail_url).text)

        comic_name_raw = root.xpath('//*[@id="content-container"]/div[1]/ul/li[3]/span/text()')
        if not comic_name_raw:
            raise RuntimeError("未能解析漫画名称，请检查页面结构是否变更")
        comic_name = comic_name_raw[0].strip()

        chapters: list[ChapterInfo] = []
        for i, li in enumerate(
            root.xpath('//*[@id="content-container"]/div[3]/div[2]/ul/li'), start=1
        ):
            href = li.xpath("./a/@href")
            txt = li.xpath("./a/text()")
            if not href or not txt:
                continue
            chapters.append(
                ChapterInfo(
                    chapter_no=i,
                    title=txt[0].strip(),
                    url=urljoin(self.base_url, href[0]),
                )
            )
        if not chapters:
            raise RuntimeError("未解析到章节列表，请检查页面结构是否变更")

        m = _DETAIL_RE.search(urlparse(detail_url).path)
        if not m:
            raise RuntimeError("详情页链接格式不正确，无法提取漫画标识")
        comic = ComicInfo(
            title=comic_name,
            detail_url=detail_url,
            site_comic_id=m.group(1),
            cover_url=self.extract_cover_url(root, detail_url),
        )
        return ComicDetail(comic=comic, chapters=chapters)

    def _collect_image_urls(self, page: Page) -> tuple[list[str], int]:
        img_urls, expected_total = self.scroll_chapter_images(page, rounds=SCROLL_ROUNDS)
        # 安全网：数量不足时从页面 HTML 补充 mhpic.net 图片
        if expected_total > 0 and len(img_urls) < expected_total:
            html_urls = list(dict.fromkeys(re.findall(
                r"https?://[^\"'\s>]*mhpic\.net[^\"'\s>]+\.(?:webp|jpg|jpeg|png)",
                page.content(),
                flags=re.IGNORECASE,
            )))
            if len(html_urls) >= expected_total:
                img_urls = html_urls
        return img_urls, expected_total

    def _fetch_chapter_image_urls(self, chapter_url: str) -> tuple[list[str], int]:
        def _attempt() -> tuple[list[str], int]:
            with self.reader(chapter_url, PAGE_TIMEOUT_MS) as page:
                self.sleep()
                urls = self.poll_window_params(page, "images_domain")
                if urls:
                    return urls, len(urls)
                img_urls, expected_total = self._collect_image_urls(page)
                if not img_urls:
                    raise RuntimeError("未提取到任何图片链接")
                return img_urls, expected_total

        return self.run_playwright_chapter(_attempt, PLAYWRIGHT_OP_TIMEOUT_SEC)
