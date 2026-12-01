# Ronin 架构

| 端 | 职责与数据权威 |
| --- | --- |
| Monarch（`backend/`） | Go API、画廊与漫画主库。Gallery CLI 和 comix CLI 共用服务端 SQLite 与媒体目录。 |
| Torrid（`android/`） | Drift 本机库。时迹由手机合并，Monarch 存修订备份。画廊工作副本绑定图库 ID。对话和随笔草稿留在手机。 |
| Northstar（`ops/web/`） | Monarch 托管的 Vue 运维与编辑页。业务写入走 API，随笔草稿存 IndexedDB。 |

随笔与积微由 Torrid 和 Northstar 编辑，经 Monarch 按[跨端契约](../../backend/data/contracts/README.md)合并。局域网 HTTPS 通过 mDNS 发现，与回环 HTTP 共用 [Go 路由](../../backend/internal/router/router.go)。`/ops/` 和 `/API/ops/local/*` 限回环。接口以路由和 CLI 源码为准。
