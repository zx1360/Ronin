// 漫画封面展示组件：按本地缓存或服务端 `/static/` 路径加载，缺图或失败时展示书本占位图。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/features/comic/common/reader_utils.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

/// 漫画封面图（支持本地文件路径与 Monarch 静态目录远程加载）。
class ComicCoverImage extends ConsumerWidget {
  final String imageUrl;
  final bool isLocal;

  const ComicCoverImage({
    super.key,
    required this.imageUrl,
    required this.isLocal,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Widget cover;
    if (imageUrl.isEmpty) {
      cover = _placeholder();
    } else if (isLocal) {
      cover = Image.file(
        File(imageUrl),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => _placeholder(),
      );
    } else {
      final apiClient = ref.watch(apiClientManagerProvider);
      final normalized = normalizeComicStaticPath(imageUrl);
      cover = Image.network(
        '${apiClient.baseUrl}/static/$normalized',
        headers: apiClient.headers,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => _placeholder(),
      );
    }
    return ClipRRect(borderRadius: BorderRadius.circular(8), child: cover);
  }

  Widget _placeholder() => ColoredBox(
    color: Colors.grey.shade200,
    child: const Center(child: Icon(Icons.book, color: Colors.grey, size: 30)),
  );
}
