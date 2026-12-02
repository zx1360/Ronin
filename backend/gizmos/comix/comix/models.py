"""轻量数据模型：适配器与调度层之间传递的漫画与章节结构。"""

from __future__ import annotations

from dataclasses import dataclass, field


@dataclass
class ComicInfo:
    """站点搜索或详情页解析出的漫画元数据。"""

    title: str
    detail_url: str
    site_comic_id: str = ""   # 站内漫画标识（slug/id）
    author: str = ""
    status: str = ""          # 连载状态
    cover_url: str = ""
    match: str = ""           # 搜索命中方式: exact/fuzzy（仅 search 使用）


@dataclass
class ChapterInfo:
    """站点解析出的单章元数据。"""

    chapter_no: int
    title: str
    url: str


@dataclass
class ComicDetail:
    """详情页解析结果：漫画元数据与有序章节列表。"""

    comic: ComicInfo
    chapters: list[ChapterInfo] = field(default_factory=list)
