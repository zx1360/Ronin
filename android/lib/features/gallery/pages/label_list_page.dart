// Gallery 标签树列表页：兼任当前媒体打标与离线优先的标签层级管理（长按拖拽调整父子关系）。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/modals/snack_bar.dart';
import 'package:torrid/core/widgets/async_value_widget/async_value_widget.dart';
import 'package:torrid/features/gallery/models/tag.dart';
import 'package:torrid/features/gallery/models/tag_tree.dart';
import 'package:torrid/features/gallery/providers/gallery_providers.dart';
import 'package:torrid/features/gallery/widgets/tag_icon_tap.dart';
import 'package:torrid/features/gallery/widgets/tag_tree_actions.dart';

/// 标签页：传入 [mediaId] 时为打标签模式，不传时为标签管理；长按行可拖拽改层级。
class LabelListPage extends ConsumerStatefulWidget {
  final String? mediaId;

  const LabelListPage({super.key, this.mediaId});

  @override
  ConsumerState<LabelListPage> createState() => _LabelListPageState();
}

class _LabelListPageState extends ConsumerState<LabelListPage> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  final Set<String> _expandedIds = {};
  bool _expandInitialized = false;

  bool get _selectMode => widget.mediaId != null;

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      try {
        await ref.read(tagTreeProvider.notifier).syncFromServer();
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tagsAsync = ref.watch(tagTreeProvider);
    final appliedTags = _selectMode
        ? ref.watch(currentMediaTagsProvider).value ?? const <Tag>[]
        : const <Tag>[];
    final appliedIds = appliedTags.map((t) => t.id).toSet();
    final favoriteIds = ref
        .watch(favoriteTagsProvider)
        .map((t) => t.id)
        .toSet();

    final allTags = tagsAsync.value ?? const <Tag>[];
    final expandableIds = {
      for (final t in allTags)
        if (t.parentId != null) t.parentId!,
    };
    final allExpanded =
        expandableIds.isNotEmpty && _expandedIds.containsAll(expandableIds);

    return Scaffold(
      appBar: AppBar(
        title: Text(_selectMode ? '选择标签' : '标签管理'),
        actions: [
          if (_selectMode &&
              ref.watch(galleryGroupProvider.select((group) => group == null)))
            _buildAutoApplyToggle(),
          IconButton(
            icon: Icon(allExpanded ? Icons.unfold_less : Icons.unfold_more),
            tooltip: allExpanded ? '全部收起' : '全部展开',
            onPressed: () => _setAllExpanded(expandableIds),
          ),
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: '添加根标签',
            onPressed: () => _createTag(null),
          ),
        ],
      ),
      body: tagsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => ErrorView(
          message: '加载失败: $error',
          onRetry: () => ref.invalidate(tagTreeProvider),
        ),
        data: (tags) {
          if (tags.isEmpty) {
            return EmptyStateView(
              icon: Icons.label_off_outlined,
              title: '暂无标签',
              action: ElevatedButton.icon(
                onPressed: () => _createTag(null),
                icon: const Icon(Icons.add),
                label: const Text('添加标签'),
              ),
            );
          }

          _initExpandedIds(tags, appliedIds);
          final byId = tagIndex(tags);
          final searching = _query.isNotEmpty;
          final visible = searching ? matchedTagIds(tags, _query) : null;
          final childrenMap = groupTagsByParent(tags);
          final nodes = flattenTagTree(
            childrenMap,
            visible: visible,
            expanded: _expandedIds,
          );

          return Column(
            children: [
              _buildSearchField(),
              if (_selectMode) _buildSelectedBar(appliedTags),
              const Divider(height: 1),
              Expanded(
                child: nodes.isEmpty
                    ? const Center(
                        child: Text(
                          '未找到匹配的标签',
                          style: TextStyle(color: Colors.grey),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        itemCount: nodes.length,
                        itemBuilder: (context, index) => _buildDraggableRow(
                          node: nodes[index],
                          byId: byId,
                          appliedIds: appliedIds,
                          favoriteIds: favoriteIds,
                          forceExpand: searching,
                        ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildAutoApplyToggle() {
    final isEnabled = ref.watch(
      galleryBrowseSettingsProvider.select((s) => s.autoApplyTags),
    );
    return IconButton(
      icon: Icon(
        isEnabled ? Icons.auto_fix_high : Icons.auto_fix_off,
        color: isEnabled ? Colors.blue : null,
      ),
      tooltip: isEnabled ? '自动套用: 开' : '自动套用: 关',
      onPressed: () => ref
          .read(galleryBrowseSettingsProvider.notifier)
          .setAutoApplyTags(!isEnabled),
    );
  }

  Widget _buildSearchField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: TextField(
        controller: _searchController,
        decoration: InputDecoration(
          hintText: '搜索标签名或路径',
          prefixIcon: const Icon(Icons.search, size: 20),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.clear, size: 18),
                  onPressed: () {
                    _searchController.clear();
                    setState(() => _query = '');
                  },
                ),
          border: const OutlineInputBorder(),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 10,
          ),
        ),
        onChanged: (value) =>
            setState(() => _query = value.trim().toLowerCase()),
      ),
    );
  }

  Widget _buildSelectedBar(List<Tag> appliedTags) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '已选 ${appliedTags.length}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
              const Spacer(),
              if (appliedTags.isNotEmpty)
                TextButton(
                  onPressed: () => ref
                      .read(currentMediaTagsProvider.notifier)
                      .setTags(const []),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('清空', style: TextStyle(fontSize: 12)),
                ),
            ],
          ),
          if (appliedTags.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 92),
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final tag in appliedTags)
                      InputChip(
                        label: Text(
                          tag.name,
                          style: const TextStyle(fontSize: 12),
                        ),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onDeleted: () => _toggleSelection(tag.id),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildDraggableRow({
    required TagNode node,
    required Map<String, Tag> byId,
    required Set<String> appliedIds,
    required Set<String> favoriteIds,
    required bool forceExpand,
  }) {
    final tag = node.tag;
    final expanded = forceExpand || _expandedIds.contains(tag.id);

    return DragTarget<String>(
      onWillAcceptWithDetails: (details) {
        final draggedId = details.data;
        if (draggedId == tag.id) return false;
        return !isAncestorOf(byId, draggedId, tag.id);
      },
      onAcceptWithDetails: (details) => _moveTag(details.data, tag.id),
      builder: (context, candidateData, _) {
        final content = _TagTileContent(
          tag: tag,
          depth: node.depth,
          selectMode: _selectMode,
          selected: appliedIds.contains(tag.id),
          favorite: favoriteIds.contains(tag.id),
          hasChildren: node.hasChildren,
          expanded: expanded,
          isDropTarget: candidateData.isNotEmpty,
          showPath: forceExpand,
          onTap: _selectMode
              ? () => _toggleSelection(tag.id)
              : (node.hasChildren ? () => _toggleExpand(tag.id) : null),
          onToggleExpand: node.hasChildren ? () => _toggleExpand(tag.id) : null,
          onToggleFavorite: () => toggleFavoriteTag(
            context,
            ref,
            tag,
            !favoriteIds.contains(tag.id),
            localFirst: true,
          ),
          onMenuAction: (action) => _handleMenuAction(action, tag),
        );

        return LongPressDraggable<String>(
          data: tag.id,
          feedback: Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.label, size: 20),
                  const SizedBox(width: 8),
                  Text(tag.name),
                ],
              ),
            ),
          ),
          childWhenDragging: Opacity(opacity: 0.4, child: content),
          child: content,
        );
      },
    );
  }

  void _initExpandedIds(List<Tag> tags, Set<String> appliedIds) {
    if (_expandInitialized) return;
    _expandInitialized = true;
    if (appliedIds.isEmpty) return;

    final byId = tagIndex(tags);
    for (final id in appliedIds) {
      _expandedIds.addAll(ancestorIds(byId, id));
    }
  }

  void _setAllExpanded(Set<String> expandableIds) {
    setState(() {
      if (_expandedIds.containsAll(expandableIds)) {
        _expandedIds.clear();
      } else {
        _expandedIds.addAll(expandableIds);
      }
    });
  }

  void _toggleExpand(String tagId) {
    setState(() {
      if (!_expandedIds.remove(tagId)) _expandedIds.add(tagId);
    });
  }

  Future<void> _toggleSelection(String tagId) async {
    final current = (ref.read(currentMediaTagsProvider).value ?? const <Tag>[])
        .map((t) => t.id)
        .toList();
    if (!current.remove(tagId)) current.add(tagId);
    try {
      await ref.read(currentMediaTagsProvider.notifier).setTags(current);
    } catch (e) {
      if (mounted) displaySnackBar(context, '保存失败: $e');
    }
  }

  Future<void> _handleMenuAction(String action, Tag tag) async {
    switch (action) {
      case 'add_child':
        await _createTag(tag.id);
      case 'rename':
        await promptRenameTag(context, ref, tag, localFirst: true);
      case 'move_to_root':
        await _moveTag(tag.id, null);
      case 'delete':
        if (await confirmDeleteTag(context, ref, tag, localFirst: true) &&
            mounted) {
          setState(() => _expandedIds.remove(tag.id));
        }
    }
  }

  Future<void> _createTag(String? parentId) async {
    final created = await promptCreateTag(
      context,
      ref,
      parentId: parentId,
      localFirst: true,
    );
    if (created && parentId != null && mounted) {
      setState(() => _expandedIds.add(parentId));
    }
  }

  Future<void> _moveTag(String tagId, String? newParentId) async {
    final moved = await moveTagWithToast(
      context,
      ref,
      tagId,
      newParentId,
      localFirst: true,
    );
    if (moved && newParentId != null && mounted) {
      setState(() => _expandedIds.add(newParentId));
    }
  }
}

class _TagTileContent extends StatelessWidget {
  final Tag tag;
  final int depth;
  final bool selectMode;
  final bool selected;
  final bool favorite;
  final bool hasChildren;
  final bool expanded;
  final bool isDropTarget;
  final bool showPath;
  final VoidCallback? onTap;
  final VoidCallback? onToggleExpand;
  final VoidCallback onToggleFavorite;
  final void Function(String action) onMenuAction;

  const _TagTileContent({
    required this.tag,
    required this.depth,
    required this.selectMode,
    required this.selected,
    required this.favorite,
    required this.hasChildren,
    required this.expanded,
    required this.isDropTarget,
    required this.showPath,
    required this.onToggleFavorite,
    required this.onMenuAction,
    this.onTap,
    this.onToggleExpand,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: EdgeInsets.only(left: depth * 20.0, right: 4),
      decoration: BoxDecoration(
        color: isDropTarget
            ? scheme.primaryContainer.withValues(alpha: 0.3)
            : (selected
                  ? scheme.primaryContainer.withValues(alpha: 0.45)
                  : null),
        border: isDropTarget
            ? Border.all(color: scheme.primary, width: 2)
            : null,
        borderRadius: BorderRadius.circular(8),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.only(left: 8, right: 2, top: 2, bottom: 2),
          child: Row(
            children: [
              if (selectMode)
                Icon(
                  selected ? Icons.check_circle : Icons.radio_button_unchecked,
                  size: 20,
                  color: selected ? scheme.primary : Colors.grey,
                )
              else
                Icon(
                  hasChildren ? Icons.folder : Icons.label,
                  size: 18,
                  color: hasChildren ? Colors.amber : Colors.grey,
                ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tag.name,
                      style: const TextStyle(fontSize: 14),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (showPath &&
                        tag.fullPath != null &&
                        tag.fullPath != tag.name)
                      Text(
                        tag.fullPath!,
                        style: TextStyle(fontSize: 11, color: Colors.grey[600]),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              TagIconTap(
                icon: favorite ? Icons.star : Icons.star_border,
                color: favorite ? Colors.amber : Colors.grey,
                tooltip: favorite ? '取消快捷标签' : '设为快捷标签',
                onTap: onToggleFavorite,
              ),
              if (hasChildren)
                TagIconTap(
                  icon: expanded ? Icons.expand_less : Icons.expand_more,
                  color: Colors.grey,
                  tooltip: expanded ? '收起' : '展开',
                  onTap: onToggleExpand,
                ),
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert, size: 20),
                tooltip: '更多操作',
                padding: EdgeInsets.zero,
                onSelected: onMenuAction,
                itemBuilder: (context) => const [
                  PopupMenuItem(
                    value: 'add_child',
                    child: ListTile(
                      leading: Icon(Icons.add),
                      title: Text('添加子标签'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                    ),
                  ),
                  PopupMenuItem(
                    value: 'rename',
                    child: ListTile(
                      leading: Icon(Icons.edit),
                      title: Text('重命名'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                    ),
                  ),
                  PopupMenuItem(
                    value: 'move_to_root',
                    child: ListTile(
                      leading: Icon(Icons.move_up),
                      title: Text('移至根级'),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                    ),
                  ),
                  PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'delete',
                    child: ListTile(
                      leading: Icon(Icons.delete, color: Colors.red),
                      title: Text('删除', style: TextStyle(color: Colors.red)),
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
