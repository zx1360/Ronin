"""网络请求安全控制、超时保护与章节图片原子下载工具。

提供公开地址 SSRF 校验、隔离环境代理的 HTTP 会话、单页流式校验下载、
`.downloading` 临时目录原子提交以及已落盘章节目录扫描复用。
"""

from __future__ import annotations

import ipaddress
import os
import random
import re
import shutil
import socket
import sys
import threading
import time
from collections.abc import Callable
from functools import cache
from pathlib import Path
from typing import Any, TypeVar
from urllib.parse import urljoin, urlsplit

import requests
from fake_useragent import UserAgent
from requests.adapters import HTTPAdapter
from urllib3.util.retry import Retry

from .image_size import ImageSizeError, get_image_info, get_image_size

MAX_IMAGE_BYTES = 64 * 1024 * 1024
IMAGE_EXTENSIONS = {".jpg", ".jpeg", ".jpe", ".jfif", ".png", ".webp", ".gif", ".bmp"}

_T = TypeVar("_T")


class OperationTimeoutError(RuntimeError):
    """阻塞操作超出上限时间（如驱动/浏览器启动挂死），调用方应立即中止而非重试。"""


def run_with_timeout(fn: Callable[[], _T], timeout_sec: float) -> _T:
    """在守护线程中执行 fn 并等待结果；超时抛 OperationTimeoutError。

    用于防止 Playwright 等外部驱动启动卡死整个下载进程。
    """
    box: dict[str, Any] = {}

    def _runner() -> None:
        try:
            box["value"] = fn()
        except BaseException as exc:  # noqa: BLE001 - 跨线程传递原始异常
            box["error"] = exc

    thread = threading.Thread(target=_runner, daemon=True)
    thread.start()
    thread.join(timeout_sec)
    if thread.is_alive():
        raise OperationTimeoutError(f"操作超过 {timeout_sec:.0f}s 未完成(疑似卡死，已放弃等待)")
    if "error" in box:
        raise box["error"]
    return box["value"]


def random_sleep(base: float, jitter: float) -> None:
    """按 [base, base + jitter) 随机等待，降低连续请求频率特征。"""
    time.sleep(base + jitter * random.random())


@cache
def _user_agent() -> UserAgent:
    return UserAgent()


def get_random_headers(user_agent: str | None = None) -> dict[str, str]:
    """生成浏览器风格请求头；未显式传入 user_agent 时随机选取。"""
    return {
        "User-Agent": user_agent or _user_agent().random,
        "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
        "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8",
        "Upgrade-Insecure-Requests": "1",
        "Sec-Fetch-Dest": "document",
        "Sec-Fetch-Mode": "navigate",
        "Sec-Fetch-Site": "same-origin",
    }


def require_public_url(url: str) -> None:
    """SSRF 校验：仅放行无内嵌凭据、标准端口(80/443)且全部解析 IP 为公网单播的 HTTP(S) URL。"""
    parsed = urlsplit(url)
    host = parsed.hostname
    if (parsed.scheme not in ("http", "https") or not host or parsed.username is not None
            or parsed.port not in (None, 80, 443)):
        raise requests.exceptions.InvalidURL("只允许访问公开 HTTP(S) 地址")
    try:
        addresses = socket.getaddrinfo(host, None, type=socket.SOCK_STREAM)
    except OSError as exc:
        raise requests.exceptions.ConnectionError(f"域名解析失败: {host}") from exc
    for address in addresses:
        ip = ipaddress.ip_address(address[4][0])
        if not ip.is_global or ip.is_multicast:
            raise requests.exceptions.InvalidURL(f"拒绝访问非公开地址: {host}")


class PublicHTTPAdapter(HTTPAdapter):
    """每次发包（含重定向目标）前强制执行 SSRF 公网地址校验的 HTTPAdapter。"""

    def send(self, request: requests.PreparedRequest, **kwargs: Any) -> requests.Response:
        require_public_url(request.url or "")
        return super().send(request, **kwargs)


def create_http_session(proxy: str | None) -> requests.Session:
    """构造带 SSRF 防护、显式代理隔离、CA 证书透传与幂等 GET 退避重试的 HTTP 会话。"""
    session = requests.Session()
    session.trust_env = False
    session.verify = os.getenv("REQUESTS_CA_BUNDLE") or os.getenv("CURL_CA_BUNDLE") or True
    session.max_redirects = 5
    if proxy:
        session.proxies = {"http": proxy, "https": proxy}
    retry = Retry(
        total=2,
        backoff_factor=0.8,
        status_forcelist=(429, 500, 502, 503, 504),
        allowed_methods=("GET",),
        respect_retry_after_header=False,
    )
    adapter = PublicHTTPAdapter(max_retries=retry)
    session.mount("http://", adapter)
    session.mount("https://", adapter)
    return session


def scan_images(save_dir: Path) -> list[dict]:
    """校验已落盘章节目录并解析每页宽高，供中断后复用原件并补写 comic_images 索引。

    按文件名前缀数字升序排列，强制校验允许的扩展名与 MAX_IMAGE_BYTES 大小上限。
    """
    entries: list[tuple[int, Path]] = []
    for path in save_dir.iterdir():
        if not path.is_file() or path.name.startswith(".") or path.name.lower() == "thumbs.db":
            continue
        if path.suffix.lower() not in IMAGE_EXTENSIONS or path.stat().st_size > MAX_IMAGE_BYTES:
            raise ImageSizeError(f"章节目录含无效图片: {path.name}")
        number = re.match(r"(\d+)", path.name)
        entries.append((int(number.group(1)) if number else 10**9, path))
    entries.sort(key=lambda item: (item[0], item[1].name))

    images: list[dict] = []
    last = 0
    for i, (number, path) in enumerate(entries, 1):
        number = max(last + 1, i if number == 10**9 else number)
        width, height = get_image_size(path)
        images.append({"sort_num": number, "file_name": path.name, "width": width, "height": height})
        last = number
    return images


def download_image_with_retry(
    session: requests.Session,
    image_url: str,
    page_path: Path,
    chapter_url: str,
    timeout: int,
    retries: int,
) -> tuple[str, int, int]:
    """流式下载单页图片至 .part，校验魔数、尺寸与上限后原子落盘；失败清理临时文件并退避重试。"""
    resolved_url = urljoin(chapter_url, image_url)
    partial = page_path.with_suffix(".part")
    headers = get_random_headers()
    headers.update({"Referer": chapter_url, "Accept": "image/webp,image/png,image/jpeg,image/gif,image/bmp"})
    last_error: Exception | None = None
    for attempt in range(retries):
        try:
            deadline = time.monotonic() + timeout
            with session.get(resolved_url, headers=headers, timeout=timeout, stream=True) as response:
                response.raise_for_status()
                with partial.open("wb") as file:
                    size = 0
                    for chunk in response.iter_content(64 * 1024):
                        size += len(chunk)
                        if size > MAX_IMAGE_BYTES:
                            raise RuntimeError("图片超过 64 MiB")
                        if time.monotonic() > deadline:
                            raise RuntimeError("图片下载超时")
                        file.write(chunk)
            ext, width, height = get_image_info(partial)
            target = page_path.with_suffix(ext)
            partial.replace(target)
            return target.name, width, height
        except Exception as exc:
            last_error = exc
            partial.unlink(missing_ok=True)
            if attempt + 1 < retries:
                random_sleep(0.8 * (attempt + 1), 0.5)
    raise RuntimeError(f"第 {int(page_path.name)} 页图片下载失败: {last_error}") from last_error


def finalize_chapter_dir(temp_dir: Path, final_dir: Path) -> None:
    """将校验完成的临时目录原子替换至正式目录。

    Windows 下杀毒软件或文件索引器可能短暂占用目录句柄导致 PermissionError，
    失败时递增退避重试；若正式目录仅残留扫描忽略的元数据文件（`.` 开头或 Thumbs.db）则先清理。
    """
    for attempt in range(3):
        try:
            if final_dir.is_dir():
                for entry in list(final_dir.iterdir()):
                    if entry.is_file() and (entry.name.startswith(".") or entry.name.lower() == "thumbs.db"):
                        entry.unlink()
                final_dir.rmdir()
            temp_dir.replace(final_dir)
            return
        except PermissionError:
            if attempt == 2:
                raise
            time.sleep(0.5 * (attempt + 1))


def download_pages_atomic(
    save_dir: str,
    chapter_url: str,
    fetch_image_urls: Callable[[str], tuple[list[str], int]],
    session: requests.Session,
    img_timeout_sec: int,
    image_retry_times: int,
    strict_expected_total: bool,
) -> list[dict]:
    """原子下载整章图片：已落盘有效原件直接复用，否则先写入 .downloading 目录，全部校验通过后提交。"""
    final_dir = Path(save_dir)
    if final_dir.is_dir() and (existing := scan_images(final_dir)):
        return existing

    temp_dir = final_dir.with_name(final_dir.name + ".downloading")
    if temp_dir.is_dir():
        shutil.rmtree(temp_dir)
    try:
        image_urls, expected = fetch_image_urls(chapter_url)
    except Exception as exc:
        raise RuntimeError(f"章节图片链接解析失败: {exc}") from exc
    if not image_urls:
        raise RuntimeError("章节未解析到图片链接")
    if len(image_urls) < expected:
        message = f"预期 {expected} 页，解析到 {len(image_urls)} 页"
        if strict_expected_total:
            raise RuntimeError(message)
        print(message, file=sys.stderr, flush=True)

    temp_dir.mkdir(parents=True)
    try:
        images: list[dict] = []
        pad = max(3, len(str(max(expected, len(image_urls)))))
        for i, image_url in enumerate(image_urls, 1):
            name, width, height = download_image_with_retry(
                session, image_url, temp_dir / f"{i:0{pad}d}", chapter_url,
                img_timeout_sec, image_retry_times,
            )
            images.append({"sort_num": i, "file_name": name, "width": width, "height": height})
            if i % 20 == 0:
                print(f"已下载 {i}/{len(image_urls)} 页", file=sys.stderr, flush=True)
            random_sleep(0.3, 0.4)
        finalize_chapter_dir(temp_dir, final_dir)
        return images
    finally:
        if temp_dir.is_dir():
            shutil.rmtree(temp_dir, ignore_errors=True)
