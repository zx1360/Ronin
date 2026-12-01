# Monarch

- 在 `backend/` 启动 `cmd/main.go` 的构建产物，配置和证书相对此目录。入口路由在 `internal/router/`，HTTP、业务进程和 SQL 分别在 handler、service、repository。
- API 和媒体用 `X-API-Key`，`api_key` 只用于本机读取。`LocalOnly` 校验回环 TCP、Host 和同源。配置及附件在 `DATA_DIR`，`STATIC_DIR/comics` 须与 `COMIC_STORAGE_ROOT` 一致。
- Gallery 入口 `gizmos/cmd/gallery/`，用 `<GALLERY_DIR>/.gallery.lock` 互斥并校验库绑定。Gallery 和 [comix](gizmos/comix/AGENTS.md) 任务共用 `taskengine`，退出回收进程树。
- 改存储或接口先看[数据库指引](AGENTS_DB.md)及[跨端契约](data/contracts/README.md)。
- AI 启用后单 worker，默认暂停，状态存 `ops_web.json`。前台对话抢占后台 VLM 或清理时，被抢占的任务回到队列并保留重试次数。侧车、索引和自拉 Ollama 空闲回收。VLM 传 `think=false`、`num_ctx`，候选由 Ollama 提供，模型不可用时保留选择。详见 [AI 数据](references/db/ai.md)。
