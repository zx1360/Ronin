"""漫画管理命令行入口，命令结果以单行 JSON 输出，进度写入 stderr。

--json 关闭交互选书。命令处理出现意外异常时，stderr 记录错误摘要，
--json 模式另在 stdout 输出 JSON 错误，默认模式则在 stderr 显示堆栈。
命令退出码为 0（成功）、2（未找到或需要选择候选）或 1（意外异常）。
"""

from __future__ import annotations

import argparse
import json
import sys

from util.common import log_stderr

from . import db, scheduler
from .scheduler import CandidateChoiceRequired, NotFound


def emit_ok(data: dict) -> None:
    print(json.dumps({"ok": True, "data": data}, ensure_ascii=False))


def emit_error(message: str, extra: dict | None = None) -> None:
    payload: dict = {"ok": False, "error": message}
    if extra:
        payload.update(extra)
    print(json.dumps(payload, ensure_ascii=False))


def configure_utf8_stdio() -> None:
    """将支持重配置的标准流设为 UTF-8。"""
    for stream in (sys.stdin, sys.stdout, sys.stderr):
        reconfigure = getattr(stream, "reconfigure", None)
        if callable(reconfigure):
            try:
                reconfigure(encoding="utf-8")
            except Exception:
                pass


def cmd_init(args: argparse.Namespace) -> None:
    """初始化漫画表并注册站点。"""
    db.init_db()
    scheduler.ensure_sites()
    emit_ok({"message": "数据库表已创建，站点已注册", "sites": db.list_sites()})


def cmd_sites(args: argparse.Namespace) -> None:
    """列出已注册的站点。"""
    emit_ok({"sites": db.list_sites()})


def cmd_search(args: argparse.Namespace) -> None:
    """从各站点搜索漫画候选。"""
    result = scheduler.search_all(args.name)
    emit_ok({"keyword": args.name, **result})


def _pick_interactively(candidates: list[dict]) -> int:
    log_stderr("存在多个候选，请选择：")
    for i, c in enumerate(candidates):
        log_stderr(f"  [{i}] [{c['site_name']}] {c['title']}  {c['detail_url']}")
    while True:
        try:
            choice = input("输入序号回车: ").strip()
            idx = int(choice)
            if 0 <= idx < len(candidates):
                return idx
        except (ValueError, EOFError):
            pass
        log_stderr("输入无效，请重新输入")


def cmd_add(args: argparse.Namespace) -> None:
    """按名称选定并登记漫画，可选下载章节。"""
    pick = args.pick
    try:
        result = scheduler.add_comic(
            name=args.name,
            site_code=args.site,
            pick=pick,
            download=not args.no_download,
            range_spec=args.range,
            latest_n=args.latest,
        )
    except CandidateChoiceRequired as exc:
        if args.json:
            raise
        pick = _pick_interactively(exc.candidates)
        result = scheduler.add_comic(
            name=args.name, site_code=args.site, pick=pick,
            download=not args.no_download, range_spec=args.range, latest_n=args.latest,
        )
    emit_ok(result)


def cmd_add_url(args: argparse.Namespace) -> None:
    """按站点详情页登记漫画，可选下载章节。"""
    emit_ok(scheduler.add_by_url(
        site_code=args.site,
        detail_url=args.url,
        download=not args.no_download,
        range_spec=args.range,
        latest_n=args.latest,
    ))


def cmd_list(args: argparse.Namespace) -> None:
    """列出已登记漫画及章节统计。"""
    emit_ok({"comics": scheduler.list_comics()})


def cmd_chapters(args: argparse.Namespace) -> None:
    """列出指定漫画的章节状态。"""
    emit_ok(scheduler.list_chapters(args.comic_id))


def cmd_download(args: argparse.Namespace) -> None:
    """按范围增量下载未完成的章节。"""
    emit_ok(scheduler.download_comic(
        args.comic_id,
        range_spec=args.range,
        latest_n=args.latest,
        retry_failed=not args.no_retry_failed,
    ))


def cmd_update_check(args: argparse.Namespace) -> None:
    """检查连载更新，可选下载新章节。"""
    emit_ok(scheduler.check_updates(
        comic_id=args.comic_id,
        all_comics=args.all,
        download=args.download,
        latest_n=args.latest,
    ))


def cmd_delete(args: argparse.Namespace) -> None:
    """删除漫画登记，可选保留本地文件。"""
    emit_ok(scheduler.delete_comic(args.comic_id, keep_files=args.keep_files))


def cmd_clean(args: argparse.Namespace) -> None:
    """回收中断残留：running 任务 + *.downloading 临时目录。"""
    result = scheduler.cleanup()
    emit_ok(result)


def cmd_sync(args: argparse.Namespace) -> None:
    """按站点顺序校正章节登记，可选补登章节或修复封面。"""
    result = scheduler.sync_comics(
        comic_id=args.comic_id,
        all_comics=args.all,
        fix_covers=not args.no_covers,
        register=not args.no_register,
        force_covers=args.force_covers,
    )
    emit_ok(result)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="comix",
        description="漫画下载管理系统（无状态 CLI，stdout 输出 JSON）",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        help="非交互模式（供 Go 服务调用：禁用候选交互并将意外异常以 JSON 输出）",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("init", help="建表并注册站点")
    p.set_defaults(func=cmd_init)

    p = sub.add_parser("sites", help="列出可用站点")
    p.set_defaults(func=cmd_sites)

    p = sub.add_parser("search", help="全站搜索漫画候选")
    p.add_argument("name", help="漫画名称关键词")
    p.set_defaults(func=cmd_search)

    p = sub.add_parser("add", help="搜索并添加漫画（可选下载）")
    p.add_argument("name", help="漫画名称关键词")
    p.add_argument("--site", help="指定站点代码（manhuayu/morui/nicemh/xmanhua）")
    p.add_argument("--pick", type=int, help="多候选时按序号选择")
    p.add_argument("--no-download", action="store_true", help="只登记不下载")
    p.add_argument("--range", help="章节区间，如 1-5,8,10-12")
    p.add_argument("--latest", type=int, help="只下载最新 N 章")
    p.set_defaults(func=cmd_add)

    p = sub.add_parser("add-url", help="按详情页 URL 直接添加漫画（跳过搜索）")
    p.add_argument("site", help="站点代码（manhuayu/morui/nicemh/xmanhua）")
    p.add_argument("url", help="漫画详情页 URL")
    p.add_argument("--no-download", action="store_true", help="只登记不下载")
    p.add_argument("--range", help="章节区间，如 1-5,8,10-12")
    p.add_argument("--latest", type=int, help="只下载最新 N 章")
    p.set_defaults(func=cmd_add_url)

    p = sub.add_parser("list", help="列出已登记漫画")
    p.set_defaults(func=cmd_list)

    p = sub.add_parser("chapters", help="查看漫画章节状态")
    p.add_argument("comic_id", type=int)
    p.set_defaults(func=cmd_chapters)

    p = sub.add_parser("download", help="增量下载漫画未完成章节")
    p.add_argument("comic_id", type=int)
    p.add_argument("--range", help="章节区间，如 1-5,8,10-12")
    p.add_argument("--latest", type=int, help="只下载最新 N 章")
    p.add_argument("--no-retry-failed", action="store_true", help="不重试 failed 章节")
    p.set_defaults(func=cmd_download)

    p = sub.add_parser("update-check", help="检查连载更新")
    p.add_argument("--comic-id", type=int, help="指定漫画")
    p.add_argument("--all", action="store_true", help="检查全部漫画")
    p.add_argument("--download", action="store_true", help="自动下载新章节")
    p.add_argument("--latest", type=int, help="自动下载时只取最新 N 章")
    p.set_defaults(func=cmd_update_check)

    p = sub.add_parser("delete", help="删除漫画（DB 记录与本地文件）")
    p.add_argument("comic_id", type=int)
    p.add_argument("--keep-files", action="store_true", help="保留本地文件")
    p.set_defaults(func=cmd_delete)

    p = sub.add_parser("clean", help="回收中断残留（running 任务与 .downloading 临时目录）")
    p.set_defaults(func=cmd_clean)

    p = sub.add_parser("sync", help="按站点章节列表补齐/重排本地章节，并可修复封面")
    p.add_argument("--comic-id", type=int, help="只处理指定漫画")
    p.add_argument("--all", action="store_true", help="处理全部非 legacy 漫画")
    p.add_argument("--no-covers", action="store_true", help="跳过封面修复")
    p.add_argument(
        "--force-covers",
        action="store_true",
        help="用站点解析结果强制覆盖已有 cover_url",
    )
    p.add_argument("--no-register", action="store_true", help="只重排/修复，不新增登记章节")
    p.set_defaults(func=cmd_sync)

    return parser


def main(argv: list[str] | None = None) -> int:
    configure_utf8_stdio()

    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        args.func(args)
    except CandidateChoiceRequired as exc:
        emit_error("需要选择候选", {"candidates": exc.candidates})
        return 2
    except NotFound as exc:
        emit_error(str(exc))
        return 2
    except Exception as exc:
        log_stderr(f"意外错误: {type(exc).__name__}: {exc}")
        if args.json:
            emit_error(f"{type(exc).__name__}: {exc}")
        else:
            import traceback
            traceback.print_exc()
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
