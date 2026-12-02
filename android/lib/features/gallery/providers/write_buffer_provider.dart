// 画廊全局离线写缓冲单例与写回失败状态提示 Provider。

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/features/gallery/providers/service_providers.dart';
import 'package:torrid/features/gallery/services/gallery_write_buffer.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

part 'write_buffer_provider.g.dart';

/// 全局 [GalleryWriteBuffer] 单例；监听网络客户端变更以在重连或切服后自动触发回传。
@Riverpod(keepAlive: true)
GalleryWriteBuffer galleryWriteBuffer(Ref ref) {
  final db = ref.watch(galleryDatabaseProvider);
  final buffer = GalleryWriteBuffer(
    db: db,
    currentClient: () => ref.read(apiClientManagerProvider),
  );
  ref.listen(apiClientManagerProvider, (_, __) => buffer.retry());
  ref.onDispose(buffer.dispose);
  buffer.retry();
  return buffer;
}

/// 供离线整理界面展示的最近一次写队列异常消息。
@Riverpod(keepAlive: true)
class GalleryWriteStatus extends _$GalleryWriteStatus {
  @override
  String? build() => null;

  void report(String message) => state = message;
  void clear() => state = null;
}
