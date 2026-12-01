# SQLite

- [sqlite.sql](references/db/sqlite.sql) 和 [comix.sql](references/db/comix.sql) 同目录。Monarch 和 Gallery 共用 `service/db` 初始化。漫画域由 Monarch 和 `comix init` 共用 schema。非漫画域加列还须更新 `migrate.go` 的 `addedColumns`。
- 读走 `db.Read`，单写走 `db.Exec`，多步写走 `db.Tx`。写池单连接，跨进程用 WAL、BEGIN IMMEDIATE 和忙等待重试。Gallery 用 FULL 提交保护入库后的源文件清理。
- 时间戳存本地定宽毫秒文本。随笔按本地日期统计，打卡日 `YYYY-MM-DD` 解析为 UTC 零点。同步行版本由应用写入。
- 测试用临时库，`MONARCH_DB_SRC` 可指定只读快照。领域语义见[用户数据](references/db/user_data.md)、[画廊](references/db/gallery.md)、[漫画](references/db/comix.md)、[AI](references/db/ai.md)。
