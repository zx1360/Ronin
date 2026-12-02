# Northstar

- 页面在 `web/src/pages/`，除纯渲染函数 `essay/markdown.vue` 外均用 `<script setup>`。同源请求和媒体 URL 走 `api.js`，bootstrap 密钥仅存内存。`store.js` 管偏好与确认，离开拦截传 `force: true`。
- 在线编辑带读取时的 `base_cursor`。草稿及图片存 IndexedDB，服务端确认后清理。
- 轮询、取消旧请求、操作互斥、离开拦截与多选复用 `usePolling`、`useLatest`、`useAction`、`useLeaveGuard`、`useSelection`。工作台按刷新间隔轮询（存储统计进行中时缩为 1 秒），任务和 AI 仅在活动时续轮询，卸载即取消。
- 浏览器专项用 `python backend/tools/smoke_ops_web.py --base <隔离地址> --case <persons|polling|essay|errors>`，全页用 `verify.ps1 -Scope ops -OpsBase <隔离地址>`。
