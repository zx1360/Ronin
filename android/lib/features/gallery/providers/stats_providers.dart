// 画廊本机记录统计、离线文件空间统计、服务端总览与已打标媒体集合 Provider。

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/features/gallery/models/gallery_overview.dart';
import 'package:torrid/features/gallery/providers/service_providers.dart';
import 'package:torrid/features/gallery/services/gallery_storage_service.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

part 'stats_providers.g.dart';

@riverpod
Stream<({int media, int tags, int links})> galleryDbStats(Ref ref) =>
    ref.watch(galleryDatabaseProvider).watchCounts();

@riverpod
Future<GalleryStorageStats> galleryStorageStats(Ref ref) {
  ref.watch(galleryFilesRevisionProvider);
  return ref.watch(galleryStorageProvider).getStorageStats();
}

/// 服务端画廊全局统计总览（`GET /API/gallery/overview`）。
@riverpod
Future<GalleryOverview> galleryServerOverview(Ref ref) async {
  final apiClient = ref.watch(apiClientManagerProvider);
  final response = await apiClient.get('/API/gallery/overview');
  return GalleryOverview.fromJson(response.data as Map<String, dynamic>);
}

/// 已绑定至少一个标签的媒体 ID 集合（用于总览页标签角标指示）。
@Riverpod(keepAlive: true)
Stream<Set<String>> mediaIdsWithTags(Ref ref) =>
    ref.watch(galleryDatabaseProvider).watchMediaIdsWithTags();
