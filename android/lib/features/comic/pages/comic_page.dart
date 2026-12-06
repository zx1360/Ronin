// 漫画首页：展示本地与按需加载的在线漫画网格，并提供目录重扫、服务端同步、可见性过滤与下载队列入口。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/modals/confirm_dialog.dart';
import 'package:torrid/core/modals/snack_bar.dart';
import 'package:torrid/core/widgets/async_value_widget/async_value_widget.dart';
import 'package:torrid/features/comic/models/comic_info.dart';
import 'package:torrid/features/comic/pages/comic_download_tasks_page.dart';
import 'package:torrid/features/comic/pages/comic_detail.dart';
import 'package:torrid/features/comic/providers/download_task_provider.dart';
import 'package:torrid/features/comic/providers/comic_actions_provider.dart';
import 'package:torrid/features/comic/providers/comic_api_providers.dart';
import 'package:torrid/features/comic/providers/comic_local_providers.dart';
import 'package:torrid/features/comic/widgets/overview_page/comic_item.dart';

/// 漫画模块主页面，默认仅展示本地目录并按需触发在线列表拉取。
class ComicPage extends ConsumerStatefulWidget {
  const ComicPage({super.key});

  @override
  ConsumerState<ComicPage> createState() => _ComicPageState();
}

class _ComicPageState extends ConsumerState<ComicPage> {
  bool _isInProgress = false;
  bool _isOnlineComicsLoaded = false;
  bool _showAllComics = false; // false=仅公开, true=全部

  Future<void> _initInfos() async {
    if (_isInProgress) return;
    final confirmed = await showConfirmDialog(
      context,
      title: '重新扫描本地漫画',
      content: '重新扫描本地漫画目录并刷新元数据？',
      confirmText: '开始扫描',
    );
    if (!confirmed || !mounted || _isInProgress) return;
    setState(() => _isInProgress = true);
    try {
      await ref.read(comicServiceProvider.notifier).refreshInfosAll();
    } catch (error) {
      if (mounted) showSnackBar(context, '扫描本地漫画失败：$error');
    } finally {
      if (mounted) setState(() => _isInProgress = false);
    }
  }

  /// 与服务端同步本地漫画状态；编排在 [ComicService.syncWithServer] 里。
  Future<void> _syncStatus() async {
    try {
      final result = await ref
          .read(comicServiceProvider.notifier)
          .syncWithServer();
      if (!mounted) return;
      showSnackBar(
        context,
        result.hasLocalComics ? result.message : '本地没有已下载的漫画',
      );
    } catch (e) {
      if (mounted) showSnackBar(context, '同步失败: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final comicInfos = ref.watch(comicInfosProvider);
    final onlineComicsAsync = _isOnlineComicsLoaded
        ? ref.watch(comicsOnlineProvider)
        : null;
    final downloadTasks = ref.watch(comicDownloadTasksProvider);
    final activeDownloadTaskCount = downloadTasks
        .where((task) => !task.isTerminal)
        .length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('漫画阅读'),
        centerTitle: true,
        actions: [
          PopupMenuButton<String>(
            tooltip: '更多操作',
            onSelected: (value) async {
              switch (value) {
                case 'download_tasks':
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const ComicDownloadTasksPage(),
                    ),
                  );
                case 'refresh_meta':
                  await _initInfos();
                case 'sync_status':
                  await _syncStatus();
                case 'toggle_visibility':
                  setState(() {
                    _showAllComics = !_showAllComics;
                  });
                  if (_isOnlineComicsLoaded) {
                    ref.invalidate(comicsOnlineProvider);
                  }
              }
            },
            itemBuilder: (context) => [
              PopupMenuItem(
                value: 'download_tasks',
                child: ListTile(
                  leading: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      const Icon(Icons.downloading_rounded),
                      if (activeDownloadTaskCount > 0)
                        Positioned(
                          right: -6,
                          top: -4,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.redAccent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              activeDownloadTaskCount > 99
                                  ? '99+'
                                  : '$activeDownloadTaskCount',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 9,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  title: const Text('下载任务'),
                  subtitle: Text(
                    activeDownloadTaskCount > 0
                        ? '$activeDownloadTaskCount 个进行中'
                        : '暂无进行中的下载',
                  ),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              const PopupMenuItem(
                value: 'refresh_meta',
                child: ListTile(
                  leading: Icon(Icons.refresh),
                  title: Text('刷新元数据'),
                  subtitle: Text('重新扫描本地漫画文件'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              const PopupMenuItem(
                value: 'sync_status',
                child: ListTile(
                  leading: Icon(Icons.sync),
                  title: Text('同步状态'),
                  subtitle: Text('检查更新章节并同步后端字段'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'toggle_visibility',
                child: ListTile(
                  leading: Icon(
                    _showAllComics ? Icons.visibility : Icons.visibility_off,
                  ),
                  title: Text(_showAllComics ? '显示全部漫画' : '仅显示公开漫画'),
                  subtitle: Text(_showAllComics ? '当前：全部' : '当前：仅公开'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],
          ),
        ],
      ),
      body: _isInProgress
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              child: Column(
                children: [
                  if (comicInfos.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: Text('未找到任何漫画', style: TextStyle(fontSize: 18)),
                      ),
                    )
                  else ...[
                    _buildSectionHeader('本地漫画'),
                    _buildComicGrid(comicInfos, isLocal: true),
                  ],
                  _buildSectionHeader(
                    '在线漫画',
                    trailing: TextButton(
                      onPressed: () {
                        setState(() => _isOnlineComicsLoaded = true);
                        ref.invalidate(comicsOnlineProvider);
                      },
                      style: TextButton.styleFrom(
                        minimumSize: const Size(80, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        backgroundColor: Colors.blue[50],
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                      child: const Text(
                        '加载',
                        style: TextStyle(
                          color: Color(0xFF0066CC),
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                  if (_isOnlineComicsLoaded && onlineComicsAsync != null)
                    AsyncValueWidget(
                      asyncValue: onlineComicsAsync,
                      dataBuilder: (comics) =>
                          _buildComicGrid(comics, isLocal: false),
                    ),
                ],
              ),
            ),
    );
  }

  Widget _buildSectionHeader(String title, {Widget? trailing}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.grey[50],
        border: BoxBorder.fromLTRB(
          bottom: BorderSide(color: Colors.grey[200]!, width: 1),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w500,
              color: Color(0xFF333333),
            ),
          ),
          if (trailing != null) trailing,
        ],
      ),
    );
  }

  Widget _buildComicGrid(List<ComicInfo> comics, {required bool isLocal}) {
    final filtered = _showAllComics
        ? comics
        : comics.where((c) => c.isPublic ?? true).toList();
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.all(10),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        childAspectRatio: 1,
        crossAxisSpacing: 6,
        mainAxisSpacing: 6,
      ),
      itemCount: filtered.length,
      itemBuilder: (context, index) {
        final comic = filtered[index];
        return GestureDetector(
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => ComicDetailPage(comicInfo: comic, isLocal: isLocal),
            ),
          ),
          child: ComicItem(comicInfo: comic, isLocal: isLocal),
        );
      },
    );
  }
}
