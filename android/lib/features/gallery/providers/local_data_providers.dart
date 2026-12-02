// 画廊本机缓存清理控制器，在写锁保护下清空本地数据库或离线缓存文件（不触碰服务端）。

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/features/gallery/providers/gallery_providers.dart';
import 'package:torrid/features/gallery/services/gallery_database_service.dart';

part 'local_data_providers.g.dart';

/// 管理本地数据库与离线媒体文件的串行清空操作；清空数据库前先校验待回传写队列。
@Riverpod(keepAlive: true)
class GalleryLocalDataController extends _$GalleryLocalDataController {
  @override
  bool build() => false;

  Future<void> clearDatabase({bool force = false}) =>
      _clear(database: true, files: false, force: force);

  Future<void> clearFiles() =>
      _clear(database: false, files: true, force: false);

  Future<void> clearAll({bool force = false}) =>
      _clear(database: true, files: true, force: force);

  Future<void> _clear({
    required bool database,
    required bool files,
    required bool force,
  }) async {
    if (state) return;
    state = true;
    final buffer = ref.read(galleryWriteBufferProvider);
    var locked = false;
    try {
      if (database && !force) {
        await buffer.confirmAndLock(requireConnection: false);
      } else {
        await buffer.lock();
      }
      locked = true;
      final db = ref.read(galleryDatabaseProvider);
      if (database &&
          !force &&
          (await db.operations()).any((op) => op.kind == 'processed')) {
        throw StateError('请先重试完成上次的标记已处理');
      }
      if (files) {
        await ref.read(galleryStorageProvider).clearAllFiles();
        ref.read(galleryFilesRevisionProvider.notifier).changed();
      }
      if (database) await db.clearAllData();
    } finally {
      if (locked) buffer.unlock();
      state = false;
    }
  }
}
