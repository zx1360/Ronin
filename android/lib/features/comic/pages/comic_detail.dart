// 漫画详情页：展示封面头部信息、继续阅读入口、阅读模式开关及本地/在线章节网格。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/features/comic/common/reader_utils.dart';
import 'package:torrid/features/comic/models/comic_info.dart';
import 'package:torrid/features/comic/providers/comic_api_providers.dart';
import 'package:torrid/features/comic/providers/comic_local_providers.dart';
import 'package:torrid/features/comic/services/comic_storage.dart';
import 'package:torrid/features/comic/widgets/detail_page/comic_header.dart';
import 'package:torrid/features/comic/widgets/detail_page/continue_read_btn.dart';
import 'package:torrid/features/comic/widgets/detail_page/chapter_section_header.dart';

/// 单部漫画详情与选章页，根据 [isLocal] 决定从本地 Drift 流或服务端接口读取章节列表。
class ComicDetailPage extends ConsumerWidget {
  final ComicInfo comicInfo;
  final bool isLocal;
  const ComicDetailPage({
    super.key,
    required this.comicInfo,
    required this.isLocal,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chaptersAsync = isLocal
        ? ref.watch(chaptersWithComicIdProvider(comicId: comicInfo.id))
        : ref.watch(onlineChaptersWithComicIdProvider(comicId: comicInfo.id));
    final comicPref = ref.watch(
      comicPrefWithComicIdProvider(comicId: comicInfo.id),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(comicInfo.comicName, overflow: TextOverflow.ellipsis),
        centerTitle: true,
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: ComicHeader(info: comicInfo, isLocal: isLocal),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  chaptersAsync.when(
                    data: (chapters) => ContinueReadingButton(
                      comicInfo: comicInfo,
                      chapters: chapters,
                      isLocal: isLocal,
                    ),
                    loading: () =>
                        const Center(child: CircularProgressIndicator()),
                    error: (error, stack) => Center(child: Text('错误：$error')),
                  ),
                  ChapterSectionHeader(comicId: comicInfo.id),
                ],
              ),
            ),
          ),
          chaptersAsync.when(
            data: (chapters) {
              if (chapters.isEmpty) {
                return const SliverToBoxAdapter(
                  child: Center(
                    child: Padding(
                      padding: EdgeInsets.all(20),
                      child: Text('未找到任何章节'),
                    ),
                  ),
                );
              }
              return SliverGrid(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  childAspectRatio: 1.5,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                ),
                delegate: SliverChildBuilderDelegate((context, index) {
                  final chapter = chapters[index];
                  return ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.grey[100],
                      foregroundColor: Colors.black87,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: BorderSide(color: Colors.grey[300]!),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                    ),
                    onPressed: () => openComicReader(
                      context,
                      comicInfo: comicInfo,
                      chapters: chapters,
                      chapterIndex: index,
                      isLocal: isLocal,
                      flipReading: comicPref.flipReading,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          getChapterTitle(chapter.dirName),
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              '第 ${chapter.chapterIndex} 章',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${chapter.imageCount} 页',
                              style: const TextStyle(
                                fontSize: 10,
                                color: Colors.grey,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                }, childCount: chapters.length),
              );
            },
            loading: () => const SliverToBoxAdapter(
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (error, stack) =>
                SliverToBoxAdapter(child: Center(child: Text('错误：$error'))),
          ),
        ],
      ),
    );
  }
}
