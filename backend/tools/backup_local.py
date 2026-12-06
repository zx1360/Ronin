"""停服后备份数据库、个人附件及配置；Gallery/Comic 原始文件需另行备份。"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import sqlite3
import sys
import uuid
from contextlib import closing
from datetime import datetime
from pathlib import Path

from dotenv import dotenv_values


def _resolve_input_path(
    cli_path: Path | None,
    env_keys: tuple[str, ...],
    dotenv_map: dict[str, str | None],
    backend_root: Path,
    default_rel: str,
) -> Path:
    """解析输入路径，命令行相对路径以当前目录为基准，环境变量和 .env 以 backend/ 为基准。"""
    if cli_path is not None:
        return cli_path.resolve()
    for source in (os.environ, dotenv_map):
        for key in env_keys:
            raw = (source.get(key) or "").strip()
            if raw:
                path = Path(raw)
                return path.resolve() if path.is_absolute() else (backend_root / path).resolve()
    return (backend_root / default_rel).resolve()


def backup(db: Path, data: Path, output: Path, env_file: Path) -> None:
    """在暂存目录生成并校验备份，再移到目标路径。

    img_storage/ 和 preferences/ 位于备份根目录，独立 JSON 配置位于 data/。
    """
    db, data, output = db.resolve(), data.resolve(), output.resolve()
    if output.exists() or output.is_relative_to(data) or output == db:
        raise ValueError("备份目标必须是数据目录之外的新目录")
    output.parent.mkdir(parents=True, exist_ok=True)
    staged = output.with_name(output.name + ".partial-" + uuid.uuid4().hex)
    try:
        with closing(sqlite3.connect(db.as_uri() + "?mode=rw", uri=True, timeout=1)) as source:
            # 独占锁保留到连接关闭，避免数据库与附件在备份期间被服务改写。
            source.execute("PRAGMA locking_mode=EXCLUSIVE")
            source.execute("BEGIN EXCLUSIVE")
            source.rollback()
            staged.mkdir()
            (staged / ".gitignore").write_text("*\n", encoding="utf-8")
            with closing(sqlite3.connect(staged / "monarch.db")) as target:
                source.backup(target)
                if target.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
                    raise RuntimeError("备份数据库校验失败")
            for module in ("essay", "booklet", "preferences"):
                relative = Path("img_storage") / module
                if (data / relative).is_dir():
                    shutil.copytree(data / relative, staged / relative)
            for name in (
                "ai_config.json",
                "ops_web.json",
                "review_presets.json",
                "preferences/preferences.json",
            ):
                path = data / name
                if path.is_file():
                    dest = staged / (name if "/" in name else f"data/{name}")
                    dest.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(path, dest)
            for name in ("server.crt", "server.key"):
                path = env_file.parent / "cert" / name
                if path.is_file():
                    (staged / "cert").mkdir(exist_ok=True)
                    shutil.copy2(path, staged / "cert" / name)
            if env_file.is_file():
                shutil.copy2(env_file, staged / "backend.env")
            (staged / "manifest.json").write_text(
                json.dumps(
                    {
                        "format_version": 1,
                        "created_at": datetime.now().astimezone().isoformat(),
                        "source_db": str(db),
                        "source_data": str(data),
                        "sqlite_version": sqlite3.sqlite_version,
                        "excluded": ["Gallery/Comic 原始文件", "Android/浏览器本机数据"],
                    },
                    ensure_ascii=False,
                    indent=2,
                ),
                encoding="utf-8",
            )
        staged.rename(output)
    finally:
        if staged.is_dir() and staged.parent == output.parent:
            shutil.rmtree(staged)


def main(argv: list[str] | None = None) -> int:
    root = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--db", type=Path)
    parser.add_argument("--data", type=Path)
    args = parser.parse_args(argv)
    env_file = root / ".env"
    dotenv_map = dotenv_values(env_file)
    db_path = _resolve_input_path(
        args.db, ("MONARCH_DB_FILE", "DB_FILE"), dotenv_map, root, "data/monarch.db"
    )
    data_path = _resolve_input_path(args.data, ("DATA_DIR",), dotenv_map, root, "data")
    try:
        backup(db_path, data_path, args.output, env_file)
    except (OSError, ValueError, sqlite3.Error, RuntimeError) as error:
        print(f"备份未完成（请先停止 Monarch 和所有 CLI）：{error}", file=sys.stderr)
        return 1
    print(f"备份已校验：{args.output.resolve()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
