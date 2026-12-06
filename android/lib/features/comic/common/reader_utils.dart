// 漫画阅读器公共工具：阅读页跳转路由、本地/远端图片路径解析与下载、进度条及纵向偏移计算。

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/modals/snack_bar.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/core/services/storage/public_storage_service.dart';
import 'package:torrid/features/comic/models/chapter_info.dart';
import 'package:torrid/features/comic/models/comic_info.dart';
import 'package:torrid/features/comic/pages/comic_read_flip.dart';
import 'package:torrid/features/comic/pages/comic_read_scroll.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

String normalizeComicStaticPath(String rawPath) =>
    rawPath.startsWith('/') ? rawPath.substring(1) : rawPath;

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
  final normalized = normalizeComicStaticPath(rawPath);
  final response = await apiClient.getBinary('/static/$normalized');
  if (response.statusCode != 200 || response.data == null) {
    throw Exception('在线图片下载失败: $rawPath');
  }
  return response.data!;
}

/// 将漫画图片字节写入系统公共漫画目录。
Future<SavedMedia?> saveComicImageBytes(
  String fileName,
  Uint8List bytes,
) {
  return PublicStorageService.saveBytes(
    subDir: PublicStorageService.dirComic,
    fileName: fileName,
    bytes: bytes,
  );
}

void showComicImageSaveResult(
  BuildContext context,
  String fileName,
  SavedMedia? saved,
) {
  showSnackBar(
    context,
    saved != null ? '图片已保存: $fileName' : '保存失败',
  );
}

/// 计算章节有效图片数：在线章节未加载图片列表时优先使用服务端声明的 [ChapterInfo.imageCount]。
int effectiveImageCount(ChapterInfo chapter) {
  final count = chapter.imageCount;
  if (count > 0) return count;
  return chapter.images.length;
}

/// 计算底部进度条值（`0.0..1.0`）；不足两页时返回 `-1` 以切换为纯文本显示。
double sliderValue(int currentIndex, int totalCount) {
  if (totalCount <= 1) return -1;
  return currentIndex / (totalCount - 1);
}

/// 解析图片访问路径：本地模式返回文件路径，在线模式规范化前导 `/` 后拼接 `/static/`。
String resolveImageUrl(
  Map<String, dynamic> image,
  bool isLocal,
  WidgetRef ref,
) {
  final rawPath = image['path'] as String;
  if (isLocal) return rawPath;
  final baseUrl = ref.read(apiClientManagerProvider).baseUrl;
  return '$baseUrl/static/${normalizeComicStaticPath(rawPath)}';
}

/// 解析为 [ImageProvider]（附带鉴权请求头），供翻页阅读模式与邻页预加载使用。
ImageProvider resolveImageProvider(
  Map<String, dynamic> image,
  bool isLocal,
  WidgetRef ref,
) {
  final rawPath = image['path'] as String;
  if (isLocal) {
    return FileImage(File(rawPath));
  }
  final apiClient = ref.read(apiClientManagerProvider);
  return NetworkImage(
    '${apiClient.baseUrl}/static/${normalizeComicStaticPath(rawPath)}',
    headers: apiClient.headers,
  );
}

/// 按目标最大宽度等比换算图片显示高度；宽高元数据缺失或非法时回退为正方形（`maxWidth`）。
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

/// 计算下拉模式下各页顶部累计偏移量（末尾附加总高度哨兵，长度恒为 `images.length + 1`）。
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
  offsets.add(current);
  return offsets;
}
