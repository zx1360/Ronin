// 相册页左侧标签树抽屉：支持多选标签筛选、常用星标展开与直达服务端的标签树增删改。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/widgets/async_value_widget/async_value_widget.dart';
import 'package:torrid/features/album/providers/album_providers.dart';
import 'package:torrid/features/gallery/models/tag.dart';
import 'package:torrid/features/gallery/models/tag_tree.dart';
import 'package:torrid/features/gallery/providers/gallery_providers.dart';
import 'package:torrid/features/gallery/widgets/tag_icon_tap.dart';
import 'package:torrid/features/gallery/widgets/tag_tree_actions.dart';

/// 标签树管理面板（相册页 Drawer）：点击筛选、星标快捷标签、菜单维护层级。
class AlbumTagTreePanel extends ConsumerStatefulWidget {
  const AlbumTagTreePanel({super.key});

  @override
  ConsumerState<AlbumTagTreePanel> createState() => _AlbumTagTreePanelState();
}

class _AlbumTagTreePanelState extends ConsumerState<AlbumTagTreePanel> {
  final Set<String> _expanded = {};
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  bool _expandInitialized = false;
  bool _showFavorites = true;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tagsAsync = ref.watch(tagTreeProvider);
    final filter = ref.watch(albumFilterProvider);
    // 快捷区随星标集合更新，选中态与树节点共用相册筛选条件。
    final favorites = ref.watch(favoriteTagsProvider);

    return Drawer(
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
              child: Row(
                children: [
                  Text('标签', style: Theme.of(context).textTheme.titleMedium),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('完成'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: TextField(
                controller: _searchController,
                decoration: InputDecoration(
                  hintText: '搜索标签名或路径',
                  prefixIcon: const Icon(Icons.search, size: 18),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear, size: 16),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                        ),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 10,
                  ),
                  border: const OutlineInputBorder(),
                ),
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _createTag(null),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text(
                        '新建根标签',
                        style: TextStyle(fontSize: 13),
                      ),
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () =>
                        ref.read(albumFilterProvider.notifier).reset(),
                    child: const Text('清除筛选', style: TextStyle(fontSize: 13)),
                  ),
                ],
              ),
            ),
            if (favorites.isNotEmpty) _buildFavoriteSection(favorites, filter),
            const Divider(height: 1),
            Expanded(
              child: AsyncValueWidget(
                asyncValue: tagsAsync,
                errorMessage: (error) => '标签加载失败: $error',
                onRetry: () => ref.invalidate(tagTreeProvider),
                dataBuilder: (tags) {
                  if (tags.isEmpty) {
                    return const Center(
                      child: Text(
                        '暂无标签',
                        style: TextStyle(color: Colors.grey, fontSize: 13),
                      ),
                    );
                  }
                  _initExpanded(tags, filter.tagIds);
                  final searching = _query.isNotEmpty;
                  final visible = searching
                      ? matchedTagIds(tags, _query)
                      : null;
                  if (searching && (visible == null || visible.isEmpty)) {
                    return const Center(
                      child: Text(
                        '未找到匹配的标签',
                        style: TextStyle(color: Colors.grey, fontSize: 13),
                      ),
                    );
                  }
                  final childrenMap = groupTagsByParent(tags);
                  final nodes = flattenTagTree(
                    childrenMap,
                    visible: visible,
                    expanded: _expanded,
                  );
                  return ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemCount: nodes.length,
                    itemBuilder: (context, index) => _buildRow(nodes[index]),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFavoriteSection(List<Tag> favorites, AlbumFilter filter) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () => setState(() => _showFavorites = !_showFavorites),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                Icon(Icons.star, size: 16, color: Colors.amber[700]),
                const SizedBox(width: 6),
                const Text('快捷标签', style: TextStyle(fontSize: 13)),
                const Spacer(),
                Icon(
                  _showFavorites ? Icons.expand_less : Icons.expand_more,
                  size: 18,
                  color: Colors.grey,
                ),
              ],
            ),
          ),
        ),
        if (_showFavorites)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Wrap(
              spacing: 6,
              runSpacing: 2,
              children: [
                for (final tag in favorites)
                  FilterChip(
                    label: Text(tag.name, style: const TextStyle(fontSize: 12)),
                    selected: filter.tagIds.contains(tag.id),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) => ref
                        .read(albumFilterProvider.notifier)
                        .toggleTag(tag.id),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildRow(TagNode node) {
    final tag = node.tag;
    final filter = ref.watch(albumFilterProvider);
    final selected = filter.tagIds.contains(tag.id);
    final expanded = _expanded.contains(tag.id);
    final scheme = Theme.of(context).colorScheme;

    return Container(
      margin: EdgeInsets.only(left: node.depth * 16.0, right: 4),
      decoration: BoxDecoration(
        color: selected
            ? scheme.primaryContainer.withValues(alpha: 0.45)
            : null,
        borderRadius: BorderRadius.circular(8),
      ),
      child: InkWell(
        onTap: () => ref.read(albumFilterProvider.notifier).toggleTag(tag.id),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.only(left: 4, right: 2, top: 2, bottom: 2),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: node.hasChildren
                    ? InkWell(
                        onTap: () => setState(() {
                          if (!_expanded.remove(tag.id)) _expanded.add(tag.id);
                        }),
                        borderRadius: BorderRadius.circular(12),
                        child: Icon(
                          expanded ? Icons.expand_more : Icons.chevron_right,
                          size: 18,
                          color: Colors.grey,
                        ),
                      )
                    : Icon(
                        Icons.label_outline,
                        size: 14,
                        color: Colors.grey[400],
                      ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Tooltip(
                  message: tag.fullPath ?? tag.name,
                  child: Text(
                    tag.name,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w600 : null,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (tag.mediaCount > 0)
                Text(
                  '${tag.mediaCount}',
                  style: TextStyle(fontSize: 11, color: Colors.grey[600]),
                ),
              TagIconTap(
                icon: tag.isFavorite ? Icons.star : Icons.star_border,
                color: tag.isFavorite ? Colors.amber : Colors.grey,
                tooltip: tag.isFavorite ? '取消快捷标签' : '设为快捷标签',
                padding: 4,
                onTap: () => toggleFavoriteTag(
                  context,
                  ref,
                  tag,
                  !tag.isFavorite,
                  localFirst: false,
                ),
              ),
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert, size: 18),
                tooltip: '更多操作',
                padding: EdgeInsets.zero,
                onSelected: (action) => _handleMenu(action, tag),
                itemBuilder: (context) => const [
                  PopupMenuItem(
                    value: 'add_child',
                    height: 40,
                    child: Text('添加子标签', style: TextStyle(fontSize: 13)),
                  ),
                  PopupMenuItem(
                    value: 'rename',
                    height: 40,
                    child: Text('重命名', style: TextStyle(fontSize: 13)),
                  ),
                  PopupMenuItem(
                    value: 'move_to_root',
                    height: 40,
                    child: Text('移至根级', style: TextStyle(fontSize: 13)),
                  ),
                  PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'delete',
                    height: 40,
                    child: Text(
                      '删除',
                      style: TextStyle(fontSize: 13, color: Colors.red),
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

  // 首次加载展开有子项的根节点和当前筛选标签的祖先，之后保留手动折叠。
  void _initExpanded(List<Tag> tags, List<String> selectedIds) {
    if (_expandInitialized) return;
    _expandInitialized = true;
    final byId = tagIndex(tags);
    final childrenMap = groupTagsByParent(tags);
    for (final root in rootTags(childrenMap)) {
      if ((childrenMap[root.id] ?? const <Tag>[]).isNotEmpty) {
        _expanded.add(root.id);
      }
    }
    for (final id in selectedIds) {
      _expanded.addAll(ancestorIds(byId, id));
    }
  }

  // 在线抽屉的标签增删改和移动直写服务端，统一使用 localFirst: false。
  Future<void> _handleMenu(String action, Tag tag) async {
    switch (action) {
      case 'add_child':
        await _createTag(tag.id);
      case 'rename':
        await promptRenameTag(context, ref, tag, localFirst: false);
      case 'move_to_root':
        if (tag.parentId != null) {
          await moveTagWithToast(context, ref, tag.id, null, localFirst: false);
        }
      case 'delete':
        if (await confirmDeleteTag(context, ref, tag, localFirst: false) &&
            mounted) {
          setState(() => _expanded.remove(tag.id));
        }
    }
  }

  Future<void> _createTag(String? parentId) async {
    final created = await promptCreateTag(
      context,
      ref,
      parentId: parentId,
      localFirst: false,
    );
    if (created && parentId != null && mounted) {
      setState(() => _expanded.add(parentId));
    }
  }
}
