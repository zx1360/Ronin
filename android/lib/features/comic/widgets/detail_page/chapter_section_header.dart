// 漫画详情页章节区标题行：提供单部漫画的翻页/下拉阅读模式持久化开关。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/features/comic/providers/comic_actions_provider.dart';
import 'package:torrid/features/comic/providers/comic_local_providers.dart';

/// 章节列表顶栏与阅读模式切换开关。
class ChapterSectionHeader extends ConsumerWidget {
  final String comicId;
  const ChapterSectionHeader({super.key, required this.comicId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final comicPref = ref.watch(comicPrefWithComicIdProvider(comicId: comicId));
    final isFlipMode = comicPref.flipReading;
    return Row(
      children: [
        const Text(
          '章节列表',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        Spacer(),
        Text(isFlipMode ? "翻页阅读" : "下拉阅读"),
        Switch(
          value: isFlipMode,
          onChanged: (bool value) {
            ref
                .read(comicServiceProvider.notifier)
                .modifyComicPref(comicId: comicId, isFlipMode: value);
          },
        ),
      ],
    );
  }
}
