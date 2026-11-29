# Monarch

- 入口 `cmd/main.go`，路由 `internal/router/`。handler 处理 HTTP，service 处理业务和进程，repository 处理 SQL。须以 `backend/` 为工作目录启动（读取 `.env` 与 `cert/`）。
- Gallery 入口 `gizmos/cmd/gallery/`（用 `<GALLERY_DIR>/.gallery.lock` 互斥并校验库绑定），漫画爬虫见 [comix 指引](gizmos/comix/AGENTS.md)。长任务共用 `service/taskengine/`，退出回收进程树。
- 业务 API 与媒体用 `X-API-Key`，`api_key` 查询参数仅限本机读取。Ops 由 `LocalOnly` 校验回环 TCP、Host 和浏览器同源。配置和附件在 `DATA_DIR`；漫画图片从 `STATIC_DIR/comics` 提供，须与 `COMIC_STORAGE_ROOT` 一致。
- SQLite 规则见[数据库指引](AGENTS_DB.md)，同步和回顾接口见[跨端契约](data/contracts/README.md)。
- AI 禁用时不启动 worker；启用后单 `workerLoop` 执行，默认暂停（状态持久化在 `ops_web.json`）。侧车、向量索引和自拉 Ollama 空闲回收。前台对话可抢占后台标注与低价值清理，中断项退回队列且不扣减重试次数。VLM 传 `think=false` 与 `num_ctx`，候选来自 Ollama，所选模型消失时保持选择。产物语义见 [AI 数据](references/db/ai.md)。
