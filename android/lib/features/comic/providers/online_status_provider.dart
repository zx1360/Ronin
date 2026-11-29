/// Comic 模块的在线数据提供者
///
/// 从服务器获取漫画和章节信息。
library;

import 'package:dio/dio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/features/comic/models/chapter_info.dart';
import 'package:torrid/features/comic/models/comic_info.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

part 'online_status_provider.g.dart';

/// 获取所有在线漫画信息（不过滤，由 UI 层控制可见性）
@riverpod
Future<List<ComicInfo>> comicsOnline(Ref ref) =>
    _fetchList(ref, '/API/comic/comic-info', ComicInfo.fromJson);

/// 根据漫画 ID 获取对应的章节信息
@riverpod
Future<List<ChapterInfo>> onlineChaptersWithComicId(
  Ref ref, {
  required String comicId,
}) => _fetchList(ref, '/API/comic/comic-info/$comicId', ChapterInfo.fromJson);

/// 根据章节 ID 获取对应的图片信息
@riverpod
Future<List<Map<String, dynamic>>> onlineImagesWithChapterId(
  Ref ref, {
  required String chapterId,
}) => _fetchList(ref, '/API/comic/chapter-info/$chapterId', (row) => row);

Future<List<T>> _fetchList<T>(
  Ref ref,
  String path,
  T Function(Map<String, dynamic>) parse,
) {
  final token = CancelToken();
  ref.onDispose(token.cancel);
  final client = ref.watch(apiClientManagerProvider);
  return ApiClient.guard(() async {
    final response = await client.get(path, cancelToken: token);
    final data = response.data;
    if (data == null) return [];
    if (data is! List) throw const FormatException('服务端返回了无效的漫画列表');
    return data
        .map((row) => parse(Map<String, dynamic>.from(row as Map)))
        .toList();
  });
}
