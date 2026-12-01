# Torrid

- `lib/app/` 管主题和 GoRouter，`core/` 放共享设施，`features/` 按业务组织。`/others` 下用 `Navigator.push`。
- 业务库由 `appDatabaseProvider` 持有，设置走 `PrefsService`。改 Drift、Riverpod 或 DTO 生成输入后跑 `dart run build_runner build`。SQLite 构建钩子下载受阻时可设 `HTTPS_PROXY`。
- 随笔、积微先上传再拉增量，数据、删除标记和主机游标同事务提交。回顾排除隐藏标签子树。时迹计时锚点存本机，启动时确认未结束计时。
- `network_config` 派生 `ApiClientManager`，网络错误走 `ApiClient.mapError`。Dart 与原生共用 `res/raw/server.crt`。根 ProviderScope 关闭自动重试，provider 销毁时取消读请求。
- `GalleryWriteBuffer` 同事务保存本地编辑和队列，服务端确认后清队列。在线相册写入走 `retryServerWrite`。标签树用 `tag_tree.dart`，视频用 `MediaVideoPlayer`，旋转由媒体视图处理。
- 对话和回顾共用 NDJSON 解析。结束或失败保存对话，删会话时清附件。图库图只传 `media_ids`，回顾预设以服务端返回更新镜像。
