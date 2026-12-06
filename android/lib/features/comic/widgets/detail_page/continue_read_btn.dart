// 漫画详情页开始/继续阅读按钮：按本机阅读进度与翻页/下拉偏好直接打开对应章节。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/features/comic/common/reader_utils.dart';
import 'package:torrid/features/comic/models/chapter_info.dart';
import 'package:torrid/features/comic/models/comic_info.dart';
import 'package:torrid/features/comic/providers/comic_local_providers.dart';

/// 根据本机保存的章节下标展示“开始阅读”或“继续阅读（第 N 章）”按钮。
class ContinueReadingButton extends ConsumerWidget {
  final ComicInfo comicInfo;
  final List<ChapterInfo> chapters;
  final bool isLocal;
  const ContinueReadingButton({
    super.key,
    required this.comicInfo,
    required this.chapters,
    required this.isLocal,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final comicPref = ref.watch(
      comicPrefWithComicIdProvider(comicId: comicInfo.id),
    );

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: ElevatedButton(
        onPressed: chapters.isEmpty
            ? null
            : () => openComicReader(
                context,
                comicInfo: comicInfo,
                chapters: chapters,
                chapterIndex: comicPref.chapterIndex.clamp(
                  0,
                  chapters.length - 1,
                ),
                isLocal: isLocal,
                flipReading: comicPref.flipReading,
              ),
        style: ElevatedButton.styleFrom(
          padding: const EdgeInsets.symmetric(vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(comicPref.chapterIndex != 0 ? '继续阅读' : '开始阅读'),
            const SizedBox(width: 8),
            if (comicPref.chapterIndex != 0)
              Text(
                style: const TextStyle(fontSize: 24, color: Colors.grey),
                '第${comicPref.chapterIndex + 1}章',
              ),
          ],
        ),
      ),
    );
  }
}
