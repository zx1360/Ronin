// 漫画总览网格卡片：展示封面、标题与章节数。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/features/comic/models/comic_info.dart';
import 'package:torrid/features/comic/widgets/comic_cover_image.dart';

/// 单个漫画网格条目。
class ComicItem extends ConsumerWidget {
  final ComicInfo comicInfo;
  final bool isLocal;
  const ComicItem({super.key, required this.comicInfo, required this.isLocal});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ComicCoverImage(
            imageUrl: comicInfo.coverImage,
            isLocal: isLocal,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          comicInfo.comicName,
          style: const TextStyle(fontSize: 12),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
        Text(
          '${comicInfo.chapterCount} 章',
          style: const TextStyle(fontSize: 10, color: Colors.grey),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}
