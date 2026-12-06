// 随笔浏览入口，共用当前筛选条件更新列表和随机重读范围。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/modals/snack_bar.dart';
import 'package:torrid/features/essay/pages/essay_label_suggestions_page.dart';
import 'package:torrid/features/essay/pages/drafts_page.dart';
import 'package:torrid/features/essay/models/essay_reread.dart';
import 'package:torrid/features/essay/pages/detail_page.dart';
import 'package:torrid/features/essay/pages/search_page.dart';
import 'package:torrid/features/essay/providers/essay_data_provider.dart';
import 'package:torrid/features/essay/providers/essay_derived_providers.dart';
import 'package:torrid/features/essay/services/essay_draft_store.dart';
import 'package:torrid/features/essay/pages/browse_body.dart';
import 'package:torrid/features/essay/pages/write_page.dart';
import 'package:torrid/features/essay/providers/essay_browse_settings_provider.dart';

import 'package:torrid/features/essay/widgets/browse/essay_filter_sheet.dart';

/// 持有页面内的重读抽选器，并显示有效筛选和本机草稿数量。
class EssayBrowsePage extends ConsumerStatefulWidget {
  const EssayBrowsePage({super.key});

  @override
  ConsumerState<EssayBrowsePage> createState() => _EssayBrowsePageState();
}

class _EssayBrowsePageState extends ConsumerState<EssayBrowsePage> {
  final _rereadPicker = EssayRereadPicker();
  bool _opening = false;

  // 按当前筛选抽取，再按 ID 重读最新记录，避免打开已删除的条目。
  Future<void> _reread() async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final essays = await ref.read(filteredEssaysProvider.future);
      if (!mounted) return;
      final selected = _rereadPicker.pick(essays, ref.read(essayLabelsProvider));
      final essay = selected == null
          ? null
          : await ref.read(essayStoreProvider).essay(selected.id);
      if (!mounted) return;
      if (essay == null) {
        showSnackBar(context, '当前筛选范围内还没有可重读的往日随笔');
        return;
      }
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => EssayDetailPage(essayId: essay.id)),
      );
    } catch (e) {
      if (mounted) showSnackBar(context, '读取失败：$e');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(browseManagerProvider);
    final draftCount = ref.watch(essayDraftsProvider).value?.length ?? 0;
    final labelIds =
        ref
            .watch(labelStreamProvider)
            .value
            ?.map((label) => label.id)
            .toSet() ??
        {};
    // 筛选摘要只统计标签目录中仍存在的 ID。
    final included = settings.selectedLabels.keys
        .where(labelIds.contains)
        .length;
    final excluded = settings.excludedLabels.keys
        .where(labelIds.contains)
        .length;
    final hasFilters = included > 0 || excluded > 0 || settings.showHidden;
    return Scaffold(
      appBar: AppBar(
        title: const Text('随笔'),
        actions: [
          IconButton(
            tooltip: 'AI 标签建议',
            icon: const Icon(Icons.auto_awesome_outlined),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const EssayLabelSuggestionsPage(),
              ),
            ),
          ),
          IconButton(
            tooltip: '本机草稿',
            icon: ExcludeSemantics(
              child: Badge.count(
                count: draftCount,
                isLabelVisible: draftCount > 0,
                child: const Icon(Icons.drafts_outlined),
              ),
            ),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const EssayDraftsPage()),
            ),
          ),
          IconButton(
            tooltip: '浏览设置',
            icon: Badge(
              isLabelVisible: hasFilters,
              child: const Icon(Icons.tune),
            ),
            onPressed: () => _showBrowseSettings(context),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const EssaySearchPage(),
                      ),
                    ),
                    icon: const Icon(Icons.search),
                    label: const Text('全文搜索'),
                  ),
                ),
                Expanded(
                  child: TextButton.icon(
                    onPressed: _opening ? null : _reread,
                    icon: const Icon(Icons.history_edu_outlined),
                    label: const Text('重读一篇'),
                  ),
                ),
              ],
            ),
          ),
          if (hasFilters)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      [
                        if (included > 0) '包含 $included',
                        if (excluded > 0) '排除 $excluded',
                        if (settings.showHidden) '含隐藏随笔',
                      ].join(' · '),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  TextButton(
                    onPressed: ref
                        .read(browseManagerProvider.notifier)
                        .clearFilters,
                    child: const Text('重置'),
                  ),
                ],
              ),
            ),
          // 分页容器首次打开最新年份，年份列表更新时按年份重新对齐页码。
          const Expanded(child: BrowseBody()),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        shape: const StadiumBorder(),
        icon: const Icon(Icons.edit_outlined),
        label: const Text('写随笔'),
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const EssayWritePage()),
        ),
      ),
    );
  }

  void _showBrowseSettings(BuildContext context) {
    showModalBottomSheet(
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) => AnimatedPadding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        duration: const Duration(milliseconds: 180),
        child: const EssayFilterSheet(),
      ),
    );
  }
}
