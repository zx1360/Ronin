// 相册多选底部操作栏、批量删除/捆绑动作封装与单张媒体详情弹窗（含人工标签、备注及只读 AI 详情）。

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/modals/snack_bar.dart';
import 'package:torrid/core/modals/text_input_dialog.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/core/utils/util.dart';
import 'package:torrid/features/album/models/ai_search_models.dart';
import 'package:torrid/features/album/providers/album_providers.dart';
import 'package:torrid/features/album/services/ai_api_service.dart';
import 'package:torrid/features/album/widgets/album_dialogs.dart';
import 'package:torrid/features/album/widgets/album_media_grid.dart';
import 'package:torrid/features/album/widgets/album_tag_picker.dart';
import 'package:torrid/features/gallery/models/media_asset.dart';
import 'package:torrid/features/gallery/models/tag.dart';
import 'package:torrid/features/gallery/providers/gallery_providers.dart';
import 'package:torrid/features/gallery/widgets/bundle_lead_dialog.dart';

/// 相册多选态底部操作栏；对应回调为 null 的按钮自动隐藏，[busy] 为 true 时禁用交互。
class AlbumSelectionBar extends StatelessWidget {
  final int count;
  final bool busy;
  final VoidCallback onClear;
  final ValueChanged<bool> onEditTags;
  final VoidCallback? onDelete;
  final VoidCallback? onRestore;
  final VoidCallback? onMessage;
  final VoidCallback? onBundle;
  final VoidCallback? onUnbundle;
  final VoidCallback? onShare;

  const AlbumSelectionBar({
    super.key,
    required this.count,
    required this.busy,
    required this.onClear,
    required this.onEditTags,
    this.onDelete,
    this.onRestore,
    this.onMessage,
    this.onBundle,
    this.onUnbundle,
    this.onShare,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final actions = [
      (Icons.label_outline, '加标签', () => onEditTags(false)),
      (Icons.label_off_outlined, '移除标签', () => onEditTags(true)),
      (Icons.link, '捆绑', onBundle),
      (Icons.delete_outline, '标记待删除', onDelete),
      (Icons.restore, '恢复', onRestore),
      (Icons.link_off, '解绑', onUnbundle),
      (Icons.share, '分享', onShare),
      (Icons.edit_note, '备注', onMessage),
    ];
    return Material(
      elevation: 4,
      color: scheme.surface,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 62,
          child: Row(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  '已选 $count',
                  style: TextStyle(color: scheme.primary),
                ),
              ),
              Expanded(
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final (icon, label, action) in actions)
                      if (action != null)
                        InkWell(
                          onTap: busy ? null : action,
                          child: Container(
                            constraints: const BoxConstraints(minWidth: 48),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  icon,
                                  size: 20,
                                  color: busy ? scheme.outline : null,
                                ),
                                const SizedBox(height: 2),
                                Text(label, style: theme.textTheme.labelMedium),
                              ],
                            ),
                          ),
                        ),
                  ],
                ),
              ),
              if (busy)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                IconButton(
                  onPressed: onClear,
                  icon: const Icon(Icons.close),
                  tooltip: '退出多选',
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 批量操作统一包装：出错弹提示，成功后执行 [onSuccess]（如清空多选）。
Future<void> runAlbumSelectionAction(
  BuildContext context,
  Future<void> Function() action, {
  VoidCallback? onSuccess,
}) async {
  try {
    await action();
    if (!context.mounted) return;
    onSuccess?.call();
  } catch (e) {
    if (context.mounted) showSnackBar(context, '操作失败: $e');
  }
}

/// 批量标记或恢复所选媒体的删除状态（标记删除前弹窗确认）。
Future<void> deleteAlbumSelection(
  BuildContext context,
  WidgetRef ref,
  List<MediaAsset> selected, {
  required bool deleted,
  VoidCallback? onSuccess,
}) async {
  final ids = [
    for (final asset in selected)
      if (asset.isDeleted != deleted) asset.id,
  ];
  if (ids.isEmpty) return;
  if (deleted && !await confirmAlbumDeletion(context, ids.length)) return;
  if (!context.mounted) return;
  await runAlbumSelectionAction(
    context,
    () => ref.read(albumActionsProvider.notifier).setDeleted(ids, deleted),
    onSuccess: onSuccess,
  );
}

/// 选择主文件并将所选媒体合并为一个捆绑组。
Future<void> bundleAlbumSelection(
  BuildContext context,
  WidgetRef ref,
  List<MediaAsset> selected, {
  VoidCallback? onSuccess,
}) async {
  final bundle = await showAlbumBundleDialog(context, selected);
  if (!context.mounted || bundle == null) return;
  await runAlbumSelectionAction(
    context,
    () => ref
        .read(albumActionsProvider.notifier)
        .bundle(bundle.leadId, bundle.memberIds),
    onSuccess: onSuccess,
  );
}

/// 将所选媒体中属于捆绑成员的项解除分组。
Future<void> unbundleAlbumSelection(
  BuildContext context,
  WidgetRef ref,
  List<MediaAsset> selected, {
  VoidCallback? onSuccess,
}) {
  final ids = [
    for (final asset in selected)
      if (asset.isGroupMember) asset.id,
  ];
  return runAlbumSelectionAction(
    context,
    () => ref.read(albumActionsProvider.notifier).unbundle(ids),
    onSuccess: onSuccess,
  );
}

/// 弹出捆绑主文件选择框，缩略图采用在线 [AlbumThumb]。
Future<({String leadId, List<String> memberIds})?> showAlbumBundleDialog(
  BuildContext context,
  List<MediaAsset> assets,
) => showBundleLeadDialog(
  context,
  assets,
  thumbnailBuilder: (asset) => AlbumThumb(asset: asset),
);

/// 单张媒体详情底部弹窗；用户点击「以图搜图」时返回当前 [MediaAsset]，否则返回 null。
///
/// 弹窗打开时并行拉取最新媒体元数据/标签与只读 AI 详情，关闭时通过独立 [CancelToken] 取消在途请求。
Future<MediaAsset?> showAlbumMediaDetail(
  BuildContext context, {
  required MediaAsset fallback,
}) {
  return showModalBottomSheet<MediaAsset>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _MediaDetailSheet(fallback: fallback),
  );
}

class _MediaDetailSheet extends ConsumerStatefulWidget {
  final MediaAsset fallback;

  const _MediaDetailSheet({required this.fallback});

  @override
  ConsumerState<_MediaDetailSheet> createState() => _MediaDetailSheetState();
}

class _MediaDetailSheetState extends ConsumerState<_MediaDetailSheet> {
  bool _busy = false;
  late MediaAsset _asset = widget.fallback;
  List<String>? _tagIds;
  bool _loadFailed = false;
  AiMediaDetail? _aiDetail;
  CancelToken? _mediaCancel;
  CancelToken? _aiCancel;

  @override
  void initState() {
    super.initState();
    _loadMedia();
    _loadAiDetail();
  }

  @override
  void dispose() {
    _mediaCancel?.cancel();
    _aiCancel?.cancel();
    super.dispose();
  }

  Future<void> _loadMedia() async {
    _mediaCancel?.cancel();
    final token = _mediaCancel = CancelToken();
    try {
      final result = await ref
          .read(galleryApiProvider)
          .queryMedia(
            ids: [widget.fallback.id],
            includeDeleted: true,
            limit: 1,
            cancelToken: token,
          );
      final asset = result.mediaAssets.firstOrNull;
      if (asset == null) throw StateError('媒体已不存在');
      if (!mounted || token.isCancelled) return;
      setState(() {
        _asset = asset;
        _tagIds = result.mediaTagLinks.map((link) => link.tagId).toList();
        _loadFailed = false;
      });
    } catch (e) {
      if (mounted && !token.isCancelled && !ApiClient.isCancelError(e)) {
        setState(() {
          _tagIds = null;
          _loadFailed = true;
        });
      }
    }
  }

  /// AI 结果读取失败（未初始化 AI 层 / 离线）时整块不展示。
  Future<void> _loadAiDetail() async {
    _aiCancel?.cancel();
    final token = _aiCancel = CancelToken();
    try {
      final detail = await ref
          .read(aiApiProvider)
          .fetchMediaDetail(widget.fallback.id, cancelToken: token);
      if (mounted && !token.isCancelled) setState(() => _aiDetail = detail);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final asset = _asset;
    final tagIds = _tagIds;
    final busy = _busy || ref.watch(albumActionsProvider);
    final canEdit = !busy && tagIds != null;
    final tags = ref.watch(tagTreeProvider).value ?? const <Tag>[];
    final byId = {for (final tag in tags) tag.id: tag};
    final linkedTags = [
      for (final id in tagIds ?? const <String>[])
        if (byId[id] != null) byId[id]!,
    ]..sort((a, b) => (a.fullPath ?? a.name).compareTo(b.fullPath ?? b.name));

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy) const LinearProgressIndicator(minHeight: 2),
            if (_loadFailed)
              TextButton.icon(
                onPressed: busy ? null : _loadMedia,
                icon: const Icon(Icons.refresh),
                label: const Text('详情加载失败，重试'),
              ),
            Row(
              children: [
                Icon(
                  asset.isVideo ? Icons.videocam : Icons.image,
                  size: 18,
                  color: Colors.grey[600],
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    fileNameOf(asset.filePath),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (asset.isDeleted)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.red.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Text(
                      '待删除',
                      style: TextStyle(fontSize: 10, color: Colors.white),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            _InfoRow(
              icon: Icons.schedule,
              text: formatDateTime(asset.capturedAt),
            ),
            _InfoRow(
              icon: Icons.sd_storage_outlined,
              text: asset.sizeBytes <= 0
                  ? '大小未知'
                  : formatFileSize(asset.sizeBytes),
            ),
            if (asset.isGroupMember)
              const _InfoRow(icon: Icons.link, text: '已捆绑到其他文件'),
            const Divider(height: 24),
            Row(
              children: [
                const Text(
                  '备注',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: canEdit ? () => _editMessage(asset) : null,
                  icon: const Icon(Icons.edit, size: 16),
                  label: const Text('编辑', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            Text(
              (asset.message == null || asset.message!.isEmpty)
                  ? '暂无备注'
                  : asset.message!,
              style: TextStyle(
                fontSize: 13,
                color: (asset.message == null || asset.message!.isEmpty)
                    ? Colors.grey
                    : null,
              ),
            ),
            const Divider(height: 24),
            Row(
              children: [
                const Text(
                  '人工标签',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: canEdit ? () => _editTags(asset, tagIds) : null,
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('修改', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            if (linkedTags.isEmpty)
              Text(
                tagIds != null
                    ? '暂无标签'
                    : _loadFailed
                    ? '标签暂不可用'
                    : '正在加载标签…',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              )
            else
              Wrap(
                spacing: 6,
                runSpacing: 0,
                children: [
                  for (final tag in linkedTags)
                    InputChip(
                      label: Text(
                        tag.name,
                        style: const TextStyle(fontSize: 12),
                      ),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onDeleted: canEdit
                          ? () => _removeTag(asset, tag.id)
                          : null,
                    ),
                ],
              ),
            if (_aiDetail != null && !_aiDetail!.isEmpty) ...[
              const Divider(height: 24),
              Row(
                children: [
                  const Icon(Icons.auto_awesome, size: 16, color: Colors.teal),
                  const SizedBox(width: 6),
                  const Text(
                    'AI 标签',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '只读',
                    style: TextStyle(fontSize: 10, color: Colors.grey[500]),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              if (_aiDetail!.vlmTags.isEmpty)
                const Text(
                  '暂无 AI 标签',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                )
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final tag in _aiDetail!.vlmTags)
                      Chip(
                        label: Text(tag, style: const TextStyle(fontSize: 12)),
                        avatar: const Icon(
                          Icons.auto_awesome,
                          size: 14,
                          color: Colors.teal,
                        ),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        side: BorderSide(
                          color: Colors.teal.withValues(alpha: 0.35),
                        ),
                      ),
                  ],
                ),
              if (_aiDetail!.caption != null) ...[
                const SizedBox(height: 10),
                Text(
                  'AI 描述',
                  style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                ),
                const SizedBox(height: 2),
                Text(_aiDetail!.caption!, style: const TextStyle(fontSize: 13)),
              ],
              if (_aiDetail!.ocrText case final ocr?) ...[
                const SizedBox(height: 10),
                const Text('识别文字'),
                SelectableText(ocr, style: const TextStyle(fontSize: 13)),
              ],
            ],
            const Divider(height: 24),
            Row(
              spacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: busy ? null : () => Navigator.pop(context, asset),
                  icon: const Icon(Icons.image_search, size: 18),
                  label: const Text('以图搜图'),
                ),
                if (asset.isDeleted)
                  OutlinedButton.icon(
                    onPressed: canEdit ? () => _restore(asset) : null,
                    icon: const Icon(Icons.restore, size: 18),
                    label: const Text('恢复'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // 忙状态覆盖写入与写后的媒体详情重读，AI 详情仍走独立的读取流程。
  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) await _loadMedia();
    } catch (e) {
      if (mounted) showSnackBar(context, '操作失败: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editMessage(MediaAsset asset) async {
    final text = await showTextInputDialog(
      context,
      title: '编辑备注',
      initial: asset.message ?? '',
      label: '备注',
      hint: '留空即清除备注',
      maxLines: 3,
    );
    if (!mounted || text == null) return;
    await _run(
      () =>
          ref.read(albumActionsProvider.notifier).setMessage([asset.id], text),
    );
  }

  Future<void> _editTags(MediaAsset asset, List<String> currentIds) async {
    final picked = await showAlbumTagPicker(
      context,
      title: '编辑标签',
      initialChecked: currentIds.toSet(),
    );
    if (!mounted || picked == null) return;
    // 以打开选择器时的标签集合为基线，只提交新增和移除的 ID。
    final current = currentIds.toSet();
    final toAdd = picked.difference(current).toList();
    final toRemove = current.difference(picked).toList();
    if (toAdd.isEmpty && toRemove.isEmpty) return;
    await _run(
      () => ref
          .read(albumActionsProvider.notifier)
          .editTags([asset.id], add: toAdd, remove: toRemove),
    );
  }

  Future<void> _removeTag(MediaAsset asset, String tagId) => _run(
    () => ref
        .read(albumActionsProvider.notifier)
        .removeTags([asset.id], [tagId]),
  );

  Future<void> _restore(MediaAsset asset) => _run(
    () =>
        ref.read(albumActionsProvider.notifier).setDeleted([asset.id], false),
  );
}

class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String text;

  const _InfoRow({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Icon(icon, size: 14, color: Colors.grey[600]),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12, color: Colors.grey[700]),
            ),
          ),
        ],
      ),
    );
  }
}
