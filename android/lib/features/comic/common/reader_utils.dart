import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/features/comic/models/chapter_info.dart';
import 'package:torrid/features/comic/models/comic_info.dart';
import 'package:torrid/features/comic/pages/comic_read_flip.dart';
import 'package:torrid/features/comic/pages/comic_read_scroll.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

/// 根据阅读偏好打开翻页或下拉阅读器。
Future<void> openComicReader(
  BuildContext context, {
  required ComicInfo comicInfo,
  required List<ChapterInfo> chapters,
  required int chapterIndex,
  required bool isLocal,
  required bool flipReading,
}) {
  return Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) => flipReading
          ? ComicReadPage(
              comicInfo: comicInfo,
              chapters: chapters,
              chapterIndex: chapterIndex,
              isLocal: isLocal,
            )
          : ComicScrollPage(
              comicInfo: comicInfo,
              chapters: chapters,
              chapterIndex: chapterIndex,
              isLocal: isLocal,
            ),
    ),
  );
}

/// 读取章节图片字节（本地文件或在线 `/static/...`）。
Future<Uint8List> loadComicImageBytes(
  Map<String, dynamic> image, {
  required bool isLocal,
  required ApiClient apiClient,
}) async {
  final rawPath = image['path']?.toString() ?? '';
  if (rawPath.isEmpty) {
    throw Exception('图片路径为空');
  }
  if (isLocal) {
    final file = File(rawPath);
    if (!await file.exists()) {
      throw Exception('本地图片不存在: $rawPath');
    }
    return file.readAsBytes();
  }
  final normalized = rawPath.startsWith('/') ? rawPath.substring(1) : rawPath;
  final response = await apiClient.getBinary('/static/$normalized');
  if (response.statusCode != 200 || response.data == null) {
    throw Exception('在线图片下载失败: $rawPath');
  }
  return response.data!;
}

/// 计算章节的有效图片数量（优先使用声明数量，其次使用列表长度）
int effectiveImageCount(ChapterInfo chapter) {
  final count = chapter.imageCount;
  if (count > 0) return count;
  return chapter.images.length;
}

/// 根据当前进度计算 Slider 值（少于两张时返回 -1 以隐藏控件）
double sliderValue(int currentIndex, int totalCount) {
  if (totalCount <= 1) return -1;
  return currentIndex / (totalCount - 1);
}

/// 解析图片的访问地址
String resolveImageUrl(
  Map<String, dynamic> image,
  bool isLocal,
  WidgetRef ref,
) {
  if (isLocal) return image['path'] as String;
  final baseUrl = ref.read(apiClientManagerProvider).baseUrl;
  return "$baseUrl/static/${image['path']}";
}

/// 解析为 ImageProvider，供翻页阅读模式使用
ImageProvider resolveImageProvider(
  Map<String, dynamic> image,
  bool isLocal,
  WidgetRef ref,
) {
  if (isLocal) {
    return FileImage(File(image['path'] as String));
  }
  final apiClient = ref.read(apiClientManagerProvider);
  final baseUrl = apiClient.baseUrl;
  final headers = apiClient.headers;
  return NetworkImage("$baseUrl/static/${image['path']}", headers: headers);
}

/// 计算图片在指定最大宽度下的显示高度（宽度异常时回退为等于宽度）
double computeImageHeight(Map<String, dynamic> image, double maxWidth) {
  final width = image['width'];
  final height = image['height'];
  if (width is num &&
      width.isFinite &&
      width > 0 &&
      height is num &&
      height.isFinite &&
      height > 0) {
    return height * (maxWidth / width);
  }
  return maxWidth;
}

/// 计算列表中每张图片的累计偏移量（用于快速定位滚动位置）
List<double> computeImageOffsets(
  List<Map<String, dynamic>> images,
  double maxWidth,
) {
  final offsets = <double>[];
  double current = 0.0;
  for (final img in images) {
    offsets.add(current);
    current += computeImageHeight(img, maxWidth);
  }
  offsets.add(current); // 最后一张底部位置，便于区间计算
  return offsets;
}
