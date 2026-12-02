# Ronin

先读[架构与数据权威](docs/architecture/instructions.md)，再读涉及端的 [Monarch](backend/AGENTS.md)、[Torrid](android/AGENTS.md) 或 [Northstar](ops/AGENTS.md) 指引。

单用户自托管项目。优先简单、易读的实现。注释和指引只记录当前约束及非显而易见的意图。

## 工作边界

- 用 PowerShell 7。运行 Monarch 时在 `backend/` 执行 `go build ./cmd`，再启动生成的 `cmd.exe`，避免临时可执行文件触发防火墙。
- `.env` 指向生产。先确认测试写入目标与生产隔离。生产测试和破坏性写入须显式备份及授权，日志和输出不得暴露明文密钥。
- 后端空闲时保持低内存、近零 CPU，避免高频轮询与空转 goroutine。新增常驻组件须先说明用途和开销并获同意。
- 验收后终止自启进程、释放端口，清理临时库和脚本。`git commit` 和 `git push` 须明确授权。

## 验证

- 按影响验证。文档和注释核对差异。单端跑相关 `go test`、`flutter test --no-pub` 或局部静态检查。Ops 在 `ops/web/` 下用 `npm.cmd test` 和 `npm.cmd run check:build`。
- 改[跨端契约](backend/data/contracts/README.md)时跑受影响端用例。迁移、删除和多步写入在临时库或只读快照副本验收旧数据与失败回滚。
- 整端验证用 `pwsh -File verify.ps1 -Scope <backend|android|ops|contracts|all>`。按需安装依赖、生成、构建和做浏览器冒烟。复用已有结果，单列失败与关键未覆盖项。
