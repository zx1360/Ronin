// Gallery 媒体管理设置页：服务端总览、离线批次下载筛选、标记已处理回传与本地缓存清理。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/constants/spacing.dart';
import 'package:torrid/core/modals/confirm_modal.dart';
import 'package:torrid/core/modals/snack_bar.dart';
import 'package:torrid/features/gallery/models/gallery_overview.dart';
import 'package:torrid/features/gallery/providers/gallery_providers.dart';
import 'package:torrid/features/gallery/services/gallery_sync_service.dart';

/// Gallery 离线同步与缓存管理设置页（危险清理动作均仅作用于本机工作副本，不触碰服务端）。
class GallerySettingPage extends ConsumerStatefulWidget {
  const GallerySettingPage({super.key});

  @override
  ConsumerState<GallerySettingPage> createState() => _GallerySettingPageState();
}

class _GallerySettingPageState extends ConsumerState<GallerySettingPage> {
  final TextEditingController _downloadLimitController = TextEditingController(
    text: '200',
  );

  @override
  void dispose() {
    _downloadLimitController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dbStatsAsync = ref.watch(galleryDbStatsProvider);
    final storageStats = ref.watch(galleryStorageStatsProvider);
    final processedStatsAsync = ref.watch(galleryProcessedStatsProvider);
    final syncProgress = ref.watch(gallerySyncServiceProvider);
    final serverOverviewAsync = ref.watch(galleryServerOverviewProvider);

    return Scaffold(
      appBar: AppBar(title: const Text("媒体管理设置")),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.sm),
        children: [
          _buildServerOverviewCard(context, serverOverviewAsync),

          const SizedBox(height: AppSpacing.sm),

          _buildDownloadFilterCard(context),

          const SizedBox(height: AppSpacing.sm),

          Card(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text("本地存储情况", style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 4),
                  dbStatsAsync.when(
                    loading: () =>
                        const Text("加载中...", style: TextStyle(fontSize: 12)),
                    error: (e, _) =>
                        Text("错误: $e", style: const TextStyle(fontSize: 12)),
                    data: (stats) => Text(
                      "DB: ${stats.media}条媒体 / ${stats.tags}标签 / ${stats.links}关联",
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: storageStats.when(
                          loading: () => const Text('正在统计文件…'),
                          error: (error, _) => Text('文件统计失败：$error'),
                          data: (stats) => Text(
                            '文件: ${stats.fileCount} 个 / ${stats.formattedSize}',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                      storageStats.isLoading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : IconButton(
                              icon: const Icon(Icons.refresh, size: 18),
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(),
                              onPressed: _handleRefreshStorageStats,
                            ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: AppSpacing.sm),

          // 显示设置
          Card(
            child: SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: 0,
              ),
              dense: true,
              secondary: const Icon(Icons.picture_in_picture_alt, size: 20),
              title: const Text("预览小窗", style: TextStyle(fontSize: 14)),
              subtitle: const Text(
                "显示下一个媒体文件的缩略图预览",
                style: TextStyle(fontSize: 11),
              ),
              value: ref.watch(
                galleryBrowseSettingsProvider.select(
                  (settings) => settings.previewWindow,
                ),
              ),
              onChanged: (value) {
                ref
                    .read(galleryBrowseSettingsProvider.notifier)
                    .setPreviewWindow(value);
              },
            ),
          ),

          const SizedBox(height: AppSpacing.sm),

          // 数据同步区
          Card(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text("数据同步", style: Theme.of(context).textTheme.titleSmall),

                  // 同步进度显示
                  if (syncProgress.status != SyncStatus.idle)
                    _buildSyncProgressIndicator(syncProgress),

                  // 下载一批媒体文件
                  Row(
                    children: [
                      const Icon(Icons.cloud_download, size: 20),
                      const SizedBox(width: 8),
                      const Text("下载:", style: TextStyle(fontSize: 13)),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 60,
                        child: TextField(
                          controller: _downloadLimitController,
                          keyboardType: TextInputType.number,
                          style: const TextStyle(fontSize: 13),
                          decoration: const InputDecoration(
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 6,
                            ),
                            hintText: '200',
                          ),
                        ),
                      ),
                      const Text(" 条", style: TextStyle(fontSize: 13)),
                      const Spacer(),
                      ElevatedButton(
                        onPressed:
                            syncProgress.status != SyncStatus.downloading &&
                                syncProgress.status != SyncStatus.uploading
                            ? _handleDownload
                            : null,
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          minimumSize: Size.zero,
                        ),
                        child: const Text("下载", style: TextStyle(fontSize: 13)),
                      ),
                    ],
                  ),

                  const Divider(height: AppSpacing.sm + 8),

                  // 标记已处理并清理本地缓存
                  Row(
                    children: [
                      const Icon(Icons.cloud_done, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: processedStatsAsync.when(
                          loading: () => const Text(
                            "加载中...",
                            style: TextStyle(fontSize: 12),
                          ),
                          error: (e, _) => Text(
                            "错误: $e",
                            style: const TextStyle(fontSize: 12),
                          ),
                          data: (stats) {
                            return Text(
                              "待标记: ${stats.mediaCount} 条 (含已删除 ${stats.deletedCount} 条)\n"
                              "回传成功后移除这批媒体的本地缓存",
                              style: const TextStyle(fontSize: 12),
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton(
                        onPressed:
                            syncProgress.status != SyncStatus.downloading &&
                                syncProgress.status != SyncStatus.uploading &&
                                (processedStatsAsync.value?.mediaCount ?? 0) > 0
                            ? _handleMarkProcessed
                            : null,
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          minimumSize: Size.zero,
                        ),
                        child: const Text(
                          "标记已处理",
                          style: TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: AppSpacing.sm),

          // 危险操作区
          Card(
            color: Colors.red.shade50,
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "危险操作",
                    style: Theme.of(
                      context,
                    ).textTheme.titleSmall?.copyWith(color: Colors.red),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    leading: const Icon(
                      Icons.delete_forever,
                      color: Colors.red,
                      size: 20,
                    ),
                    title: const Text("清空数据库", style: TextStyle(fontSize: 13)),
                    subtitle: const Text(
                      "删除所有记录",
                      style: TextStyle(fontSize: 11),
                    ),
                    onTap: _handleClearDatabase,
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    leading: const Icon(
                      Icons.folder_delete,
                      color: Colors.red,
                      size: 20,
                    ),
                    title: const Text("清空文件夹", style: TextStyle(fontSize: 13)),
                    subtitle: const Text(
                      "删除 /gallery/ 下所有文件",
                      style: TextStyle(fontSize: 11),
                    ),
                    onTap: _handleClearFiles,
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    leading: const Icon(
                      Icons.delete_sweep,
                      color: Colors.red,
                      size: 20,
                    ),
                    title: const Text("清空所有数据", style: TextStyle(fontSize: 13)),
                    subtitle: const Text(
                      "完全重置",
                      style: TextStyle(fontSize: 11),
                    ),
                    onTap: _handleClearAll,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildServerOverviewCard(
    BuildContext context,
    AsyncValue<GalleryOverview> overviewAsync,
  ) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text("服务端总览", style: Theme.of(context).textTheme.titleSmall),
                const Spacer(),
                GestureDetector(
                  onTap: () => ref.invalidate(galleryServerOverviewProvider),
                  child: const Icon(Icons.refresh, size: 16),
                ),
              ],
            ),
            const SizedBox(height: 4),
            overviewAsync.when(
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.all(8),
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
              error: (e, _) => Text(
                "加载失败: $e",
                style: const TextStyle(color: Colors.red, fontSize: 12),
              ),
              data: (overview) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 文件统计行
                  Wrap(
                    spacing: 12,
                    runSpacing: 2,
                    children: [
                      _statChip("文件总数", "${overview.totalMedia}"),
                      _statChip(
                        "图片",
                        "${overview.imageCount} (${overview.imagePercent})",
                      ),
                      _statChip(
                        "视频",
                        "${overview.videoCount} (${overview.videoPercent})",
                      ),
                      _statChip("总大小", overview.formattedSize),
                    ],
                  ),
                  const SizedBox(height: 4),
                  // 标签统计行
                  Wrap(
                    spacing: 12,
                    runSpacing: 2,
                    children: [
                      _statChip("标签", "${overview.totalTags}"),
                      _statChip("根标签", "${overview.rootTags}"),
                      _statChip("关联数", "${overview.totalLinks}"),
                    ],
                  ),
                  const SizedBox(height: 4),
                  // 同步统计行
                  Wrap(
                    spacing: 12,
                    runSpacing: 2,
                    children: [
                      _statChip("最少处理次数", "${overview.syncStats.minSyncCount}"),
                      _statChip("最多处理次数", "${overview.syncStats.maxSyncCount}"),
                      _statChip(
                        "平均处理次数",
                        overview.syncStats.avgSyncCount.toStringAsFixed(1),
                      ),
                    ],
                  ),
                  const Text(
                    '统计未删除媒体；每次「标记已处理」增加 1 次',
                    style: TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                  // 年份分布
                  if (overview.yearStats.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 2,
                      children: overview.yearStats
                          .take(6) // 最多显示6个年份
                          .map(
                            (ys) =>
                                _statChip("${ys.year}年", "${ys.mediaCount}条"),
                          )
                          .toList(),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statChip(String label, String value) {
    return RichText(
      text: TextSpan(
        style: const TextStyle(fontSize: 12, color: Colors.black87),
        children: [
          TextSpan(
            text: "$label: ",
            style: const TextStyle(color: Colors.grey),
          ),
          TextSpan(text: value),
        ],
      ),
    );
  }

  Widget _buildDownloadFilterCard(BuildContext context) {
    final filters = ref.watch(galleryDownloadFiltersProvider);
    final controller = ref.read(galleryDownloadFiltersProvider.notifier);
    final serverOverview = ref.watch(galleryServerOverviewProvider).value;

    // 动态年份范围：服务端最早年份 ~ 今年（空库返回 0 时回落到 2000，避免与“全部”值 0 冲突）
    final int maxYear = DateTime.now().year;
    final rawMin = serverOverview?.minYear ?? 0;
    final minYear = (rawMin > 0 && rawMin <= maxYear)
        ? rawMin
        : (maxYear < 2000 ? maxYear : 2000);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text("下载筛选", style: Theme.of(context).textTheme.titleSmall),
                const Spacer(),
                GestureDetector(
                  onTap: () => _showFilterWarning(context),
                  child: Icon(
                    Icons.warning_amber_rounded,
                    size: 16,
                    color: Colors.orange.shade300,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),

            // MIME类型筛选
            Row(
              children: [
                const Text("类型:", style: TextStyle(fontSize: 12)),
                const SizedBox(width: 8),
                _FilterChip(
                  label: "全部",
                  selected: filters.mimeType.isEmpty,
                  onTap: () => controller.update(mimeType: ''),
                ),
                _FilterChip(
                  label: "图片",
                  selected: filters.mimeType == 'image',
                  onTap: () => controller.update(mimeType: 'image'),
                ),
                _FilterChip(
                  label: "视频",
                  selected: filters.mimeType == 'video',
                  onTap: () => controller.update(mimeType: 'video'),
                ),
              ],
            ),
            const SizedBox(height: 4),

            // 排序方式
            Row(
              children: [
                const Text("排序:", style: TextStyle(fontSize: 12)),
                const SizedBox(width: 8),
                Expanded(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    isDense: true,
                    value: filters.sortBy.isEmpty ? 'default' : filters.sortBy,
                    style: const TextStyle(fontSize: 12, color: Colors.black87),
                    items: const [
                      DropdownMenuItem(value: 'default', child: Text("默认")),
                      DropdownMenuItem(
                        value: 'captured_at',
                        child: Text("文件日期"),
                      ),
                      DropdownMenuItem(
                        value: 'size_bytes',
                        child: Text("文件大小"),
                      ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        controller.update(
                          sortBy: value == 'default' ? '' : value,
                        );
                      }
                    },
                  ),
                ),
                const SizedBox(width: 4),
                _FilterChip(
                  label: filters.sortOrder == 'asc' ? "↑升" : "↓降",
                  selected: true,
                  onTap: () => controller.update(
                    sortOrder: filters.sortOrder == 'asc' ? 'desc' : 'asc',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),

            Row(
              children: [
                const Text("日期:", style: TextStyle(fontSize: 12)),
                const SizedBox(width: 8),
                _buildDateDropdown(
                  width: 68,
                  value: filters.year,
                  emptyLabel: '全部',
                  values: [
                    if (filters.year != 0 &&
                        (filters.year < minYear || filters.year > maxYear))
                      filters.year,
                    for (var y = maxYear; y >= minYear; y--) y,
                  ],
                  onChanged: (v) => controller.update(year: v),
                ),
                const Text("年", style: TextStyle(fontSize: 12)),
                const SizedBox(width: 4),
                if (filters.year > 0) ...[
                  _buildDateDropdown(
                    width: 56,
                    value: filters.month,
                    emptyLabel: '不限',
                    values: List.generate(12, (i) => i + 1),
                    onChanged: (v) => controller.update(month: v),
                  ),
                  const Text("月", style: TextStyle(fontSize: 12)),
                  const SizedBox(width: 4),
                  if (filters.month > 0) ...[
                    _buildDateDropdown(
                      width: 56,
                      value: filters.day,
                      emptyLabel: '不限',
                      values: List.generate(31, (i) => i + 1),
                      onChanged: (v) => controller.update(day: v),
                    ),
                    const Text("日", style: TextStyle(fontSize: 12)),
                    const SizedBox(width: 4),
                  ],
                ],
                if (filters.year > 0)
                  TextButton.icon(
                    onPressed: () => controller.update(year: 0),
                    icon: const Icon(Icons.clear, size: 12),
                    label: const Text("清除", style: TextStyle(fontSize: 11)),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      minimumSize: Size.zero,
                    ),
                  ),
              ],
            ),

            const SizedBox(height: 4),
            Text(
              "注意: 修改筛选条件后需重新点击\"下载\"生效",
              style: TextStyle(fontSize: 10, color: Colors.grey[600]),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDateDropdown({
    required double width,
    required int value,
    required String emptyLabel,
    required List<int> values,
    required ValueChanged<int> onChanged,
  }) {
    return SizedBox(
      width: width,
      child: DropdownButton<int>(
        isExpanded: true,
        isDense: true,
        iconSize: 16,
        value: value,
        style: const TextStyle(fontSize: 12, color: Colors.black87),
        items: [
          DropdownMenuItem(
            value: 0,
            child: Text(emptyLabel, style: const TextStyle(fontSize: 12)),
          ),
          for (final item in values)
            DropdownMenuItem(
              value: item,
              child: Text('$item', style: const TextStyle(fontSize: 12)),
            ),
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      ),
    );
  }

  void _showFilterWarning(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('下载筛选注意事项', style: TextStyle(fontSize: 16)),
        content: const Text(
          '下次下载会按新的类型、排序和日期从服务端筛选，跳过本机已有记录。'
          '本地已有记录和未回传编辑会保留，缺失的缩略图和预览图仍会补齐。',
          style: TextStyle(fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Widget _buildSyncProgressIndicator(SyncProgress progress) {
    Color color;
    IconData icon;

    switch (progress.status) {
      case SyncStatus.downloading:
        color = Colors.blue;
        icon = Icons.cloud_download;
        break;
      case SyncStatus.uploading:
        color = Colors.green;
        icon = Icons.cloud_upload;
        break;
      case SyncStatus.success:
        color = Colors.green;
        icon = Icons.check_circle;
        break;
      case SyncStatus.error:
        color = Colors.red;
        icon = Icons.error;
        break;
      default:
        color = Colors.grey;
        icon = Icons.sync;
    }

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  progress.message ?? '',
                  style: TextStyle(color: color),
                ),
              ),
              if (progress.status == SyncStatus.downloading)
                TextButton(
                  onPressed: () {
                    ref.read(gallerySyncServiceProvider.notifier).cancel();
                  },
                  child: const Text('取消'),
                ),
            ],
          ),
          if (progress.total > 0) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: progress.progress,
              backgroundColor: color.withValues(alpha: 0.2),
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
            const SizedBox(height: 4),
            Text(
              '${progress.current} / ${progress.total}',
              style: TextStyle(fontSize: 12, color: color),
            ),
          ],
          if (progress.error != null) ...[
            const SizedBox(height: 8),
            Text(
              progress.error!,
              style: const TextStyle(color: Colors.red, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _handleRefreshStorageStats() async {
    try {
      final stats = await ref.refresh(galleryStorageStatsProvider.future);
      if (mounted) {
        displaySnackBar(
          context,
          '统计已刷新: ${stats.fileCount} 个文件, ${stats.formattedSize}',
        );
      }
    } catch (e) {
      if (mounted) displaySnackBar(context, '刷新失败: $e');
    }
  }

  Future<void> _handleDownload() async {
    final limit = int.tryParse(_downloadLimitController.text) ?? 200;
    await ref
        .read(gallerySyncServiceProvider.notifier)
        .downloadBatch(limit: limit);
  }

  Future<void> _handleMarkProcessed() async {
    final confirmed = await showConfirmDialog(
      context: context,
      title: '标记已处理',
      content:
          '将把队列前段（含当前浏览位置与最后操作位置）的媒体在服务端标记为已处理，'
          '并从本地缓存删除其记录与缩略图/预览图，确定继续？',
    );
    if (confirmed && mounted) {
      await ref
          .read(gallerySyncServiceProvider.notifier)
          .markProcessedAndClean();
    }
  }

  Future<void> _handleClearDatabase() async {
    final confirmed = await showConfirmDialog(
      context: context,
      title: '清空数据库',
      content: '确定要清空所有数据库记录吗？此操作不可恢复！',
      danger: true,
    );
    if (confirmed && mounted) {
      final controller = ref.read(galleryLocalDataControllerProvider.notifier);
      await _clearLocal(
        controller.clearDatabase,
        forceAction: () => controller.clearDatabase(force: true),
      );
    }
  }

  Future<void> _handleClearFiles() async {
    final confirmed = await showConfirmDialog(
      context: context,
      title: '清空文件夹',
      content: '确定要清空所有媒体文件吗？此操作不可恢复！',
      danger: true,
    );
    if (confirmed && mounted) {
      await _clearLocal(
        ref.read(galleryLocalDataControllerProvider.notifier).clearFiles,
      );
    }
  }

  Future<void> _handleClearAll() async {
    final confirmed = await showConfirmDialog(
      context: context,
      title: '清空所有数据',
      content: '确定要清空数据库和所有文件吗？此操作不可恢复！',
      danger: true,
    );
    if (confirmed && mounted) {
      final controller = ref.read(galleryLocalDataControllerProvider.notifier);
      await _clearLocal(
        controller.clearAll,
        forceAction: () => controller.clearAll(force: true),
      );
    }
  }

  Future<void> _clearLocal(
    Future<void> Function() action, {
    Future<void> Function()? forceAction,
  }) async {
    var message = '本机数据已清理';
    try {
      await action();
    } catch (error) {
      if (forceAction != null && mounted) {
        final force = await showConfirmDialog(
          context: context,
          title: '未能先回传本机修改',
          content: '清空前同步失败：$error\n\n是否放弃未回传的本机修改并强制清空本地缓存？（不会影响服务端已有数据）',
          confirmText: '强制清空',
          danger: true,
        );
        if (force && mounted) {
          try {
            await forceAction();
            if (mounted) displaySnackBar(context, '已强制清空本地缓存');
            return;
          } catch (forceError) {
            message = '强制清理失败：$forceError';
          }
        } else {
          return;
        }
      } else {
        message = '清理失败：$error';
      }
    }
    if (mounted) displaySnackBar(context, message);
  }
}

class _FilterChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Material(
        color: selected
            ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.15)
            : Colors.grey.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11,
                color: selected
                    ? Theme.of(context).colorScheme.primary
                    : Colors.grey[700],
                fontWeight: selected ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
