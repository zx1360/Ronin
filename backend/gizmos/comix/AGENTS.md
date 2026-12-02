# comix

- CLI 参数与 JSON 见[对接协议](docs/协议文档.md)。Monarch 注入 `MONARCH_DB_FILE` 和 `COMIC_STORAGE_ROOT`。独立运行从 `backend/.env` 取库路径，本地 `.env` 只配爬虫。手动写入须与 Monarch 写任务错开。
- 手动命令与 `scripts/check_updates.py` 共用 `scheduler.py`。多步写用 `db.transaction()`，时间用 `db.NOW_SQL`。章节占号及 URL 冲突由 `insert_chapters` 处理，下载使用返回的 ID。
- 原子下载和宽高解析见 `util/`。校验后提交 `.downloading`，再同事务写图片索引和任务状态。失败清临时目录，重试复用有效原件。
- 路径、封面与 `legacy` 资源兼容见[漫画数据](../../references/db/comix.md)。
