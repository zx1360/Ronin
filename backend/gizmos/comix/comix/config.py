"""运行配置加载与漫画存储路径解析。

配置优先级为进程环境变量 > backend/.env > comix/.env；相对路径统一按 backend/ 解析。
"""

from __future__ import annotations

import os
from pathlib import Path

from dotenv import load_dotenv

PROJECT_ROOT = Path(__file__).resolve().parent.parent
BACKEND_ROOT = PROJECT_ROOT.parent.parent

load_dotenv(BACKEND_ROOT / ".env")


def _resolve(raw: str, default: Path) -> str:
    """相对路径一律按 backend/ 解析，统一为规范化的绝对路径。"""
    value = raw.strip() if raw else ""
    path = Path(value) if value else default
    if not path.is_absolute():
        path = BACKEND_ROOT / path
    return str(path.resolve())


DB_FILE = _resolve(
    os.getenv("MONARCH_DB_FILE") or os.getenv("DB_FILE", ""),
    BACKEND_ROOT / "data" / "monarch.db",
)

# 建表脚本真源（Monarch 启动时执行同一份脚本）
SCHEMA_FILE = str(BACKEND_ROOT / "references" / "db" / "comix.sql")

# 漫画存储根目录（其下直接是 {comic_id}/{chapter_id}/... 与 legacy 名称目录）
COMIC_STORAGE_ROOT = _resolve(
    os.getenv("COMIC_STORAGE_ROOT", ""),
    BACKEND_ROOT.parent / "_static" / "comics",
)

load_dotenv(PROJECT_ROOT / ".env")
COMIX_MAX_WORKERS = int(os.getenv("COMIX_MAX_WORKERS", "2"))
IMG_TIMEOUT_SEC = int(os.getenv("IMG_TIMEOUT_SEC", "20"))
IMAGE_RETRY_TIMES = int(os.getenv("IMAGE_RETRY_TIMES", "4"))
PAGE_TIMEOUT_SEC = int(os.getenv("PAGE_TIMEOUT_SEC", "20"))
CHAPTER_RETRY_TIMES = int(os.getenv("CHAPTER_RETRY_TIMES", "2"))


def storage_path(rel_dir: str) -> str:
    """将 DB 中的相对路径（形如 `comics/{comic_id}/{chapter_id}` 或文件）解析为存储根内绝对路径。

    `comics/` 前缀与 /static 服务路径保持一致；拒绝根目录本身及越界路径。
    """
    relative = rel_dir.removeprefix("comics/")
    root = Path(COMIC_STORAGE_ROOT).resolve()
    path = (root / relative).resolve()
    if path == root or not path.is_relative_to(root):
        raise ValueError(f"漫画存储路径无效: {rel_dir!r}")
    return str(path)
