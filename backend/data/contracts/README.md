# 跨端契约

样例 `user_data.json` 覆盖版本合并、删除、重复提交与时间语义。`ai.json` 覆盖对话默认值、模型候选和轻量进度。按需运行 `pwsh -File verify.ps1 -Scope contracts`，单端可用 `pwsh -File backend/tools/check_contracts.ps1 -Scope <backend|android|ops>`。整端测试已包含这些用例。

## 随笔与积微

- `GET /API/user-data/sync/:module?sync_version=2&after=<cursor>` 同快照返回变化行、`tombstones` 和新游标。游标来自服务端递增 revision。省略游标或传 0 读取全量，失效时重新全量合并。数据与游标同批应用，失败保留已提交快照。
- `POST /API/user-data/sync/:module` 与 `backup/:module` 在随笔和积微使用 v2 完整行与显式 tombstone。较新 `updated_at` 获胜，同时间保留服务端记录，删除与记录同时间时删除优先。随笔声明 `essay_schema_version=3` 后另按 `labels_updated_at` 合并关联标签。偏好整体替换。
- Northstar 用 `POST /API/user-data/edit/:module` 携带读取快照的 `base_cursor`。过期返回 409 和 `sync_conflict`，数据库与附件一并回滚。随笔写入附带 `?receipt=1`，响应须含 `essay_receipts`（`content_saved`/`labels_saved`）才清理浏览器草稿。接口失败或缺失时保留浏览器输入，不清理草稿。
- 同样式同日多 ID 打卡按版本归一并为落败 ID 写 tombstone。仍有更新的关联记录时拒绝删除样式。标签树和引用失败均回滚。合并后重算统计，已存在的附件按不可变文件名保留。详见[用户数据存储](../../references/db/user_data.md)。

尚无偏好备份时，`GET /API/user-data/sync/preferences` 返回 404 和 `preferences_not_backed_up`，客户端保留本机设置并继续完成同步。

## 时迹

`GET /API/user-data/trace/backup` 在无备份时返回 revision 0 和 `snapshot: null`。PUT 提交读取的 revision 与合并后的快照，过期返回 409，成功返回新 revision。快照使用 `format_version: 1`，包含 `scenes`、`items`、`tags`、`sessions`，时刻使用毫秒绝对时间。颜色用 `#RRGGBB`，恢复同时接受 ARGB 整数格式。场景删除值为空、`keep`（历史归到「其他」）或 `erase`（删除关联记录）。

## AI

对话和回顾返回 NDJSON，回顾先发 `stats` 再发正文增量。Torrid 发起 `/API/ai/review` 前先通过 `/API/user-data/check-images/essay` 确认服务端 `essay_schema_version=3`。客户端处理 `notice`、`aborted` 及开始流前的 JSON 503。网页合并轻量进度时保留已有诊断和候选模型。回顾预设由服务端整体保存，客户端用返回值更新镜像。

- `POST /API/ai/essay/suggestions` 接收单篇随笔、现有标签 ID 和候选标签路径。指定分支时由客户端提供可见子树的候选项，返回新增与移除建议，审核写入仍走随笔存储和同步。
- `GET /API/ai/cleanup` 分页返回低价值候选及队列进度。`POST /API/ai/cleanup/scan` 按 `limit` 提交未筛选文件，0 表示全量。近重复和低价值审核共用 `/API/ai/duplicates/ignore` 及其恢复接口。
- `GET /API/ai/related/:id` 返回已捆绑媒体，以及拍摄时间接近、向量相似的候选。推荐删除和捆绑用 `PATCH /API/gallery/media/selected`，请求体与 `PATCH /API/gallery/media` 一致。操作若会改变未选组员的状态，或把已保留文件标记待删除，则返回 409，整批不写入。
