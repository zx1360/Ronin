// 画廊本地数据库、缓存文件存储与文件修订号基础服务 Provider。

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/core/services/storage/app_database.dart';
import 'package:torrid/features/gallery/services/gallery_database_service.dart';
import 'package:torrid/features/gallery/services/gallery_storage_service.dart';

part 'service_providers.g.dart';

@Riverpod(keepAlive: true)
GalleryDatabaseService galleryDatabase(Ref ref) {
  return GalleryDatabaseService(ref.watch(appDatabaseProvider));
}

@Riverpod(keepAlive: true)
GalleryStorageService galleryStorage(Ref ref) {
  return GalleryStorageService(ref.watch(galleryDatabaseProvider).libraryId);
}

/// 本地缓存文件变更计数器，下载补齐或清理文件后递增以触发视图与容量统计刷新。
@Riverpod(keepAlive: true)
class GalleryFilesRevision extends _$GalleryFilesRevision {
  @override
  int build() => 0;

  void changed() => state++;
}
