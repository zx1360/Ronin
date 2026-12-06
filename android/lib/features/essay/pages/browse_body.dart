// 随笔浏览页主体：以 PageView 承载总览页（year='-1'）与各年份页，并在年份列表变更时保持页码对齐。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/features/essay/pages/browse_list.dart';
import 'package:torrid/features/essay/providers/essay_derived_providers.dart';

/// 随笔浏览分页容器，第 0 页为全部年份总览，其余页按降序年份排列。
class BrowseBody extends ConsumerStatefulWidget {
  const BrowseBody({super.key});

  @override
  ConsumerState<BrowseBody> createState() => BrowseBodyState();
}

/// 暴露 [scrollToTop] 给外层控制，内部维护各年份列表的滚动引用与页面切换对齐。
class BrowseBodyState extends ConsumerState<BrowseBody> {
  final _controller = PageController();
  final _currentPage = ValueNotifier(0);
  bool _hasData = false;

  final GlobalKey<BrowseListState> _allYearsKey = GlobalKey();
  final Map<String, GlobalKey<BrowseListState>> _partKeys = {};
  List<String> _years = [];

  @override
  void dispose() {
    _controller.dispose();
    _currentPage.dispose();
    super.dispose();
  }

  /// 滚动当前激活页列表至顶部。
  void scrollToTop() {
    final page = _currentPage.value;
    if (page == 0) {
      _allYearsKey.currentState?.scrollToTop();
    } else {
      final partKey = page <= _years.length
          ? _partKeys[_years[page - 1]]
          : null;
      partKey?.currentState?.scrollToTop();
    }
  }

  GlobalKey<BrowseListState> _getPartKey(String year) {
    return _partKeys.putIfAbsent(year, () => GlobalKey<BrowseListState>());
  }

  void _goToPage(int page) {
    final distance = (page - _currentPage.value).abs();
    if (!_controller.hasClients || distance == 0) return;
    if (distance > 1) {
      _controller.jumpToPage(page);
      return;
    }
    _controller.animateToPage(
      page,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
  }

  void _jumpAfterLayout(int page) {
    final years = _years;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_controller.hasClients || !identical(_years, years)) {
        return;
      }
      _controller.jumpToPage(page);
      _currentPage.value = page;
      _hasData = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final currentPage = _currentPage.value;
    final activeYear = currentPage > 0 && currentPage <= _years.length
        ? _years[currentPage - 1]
        : null;
    _years = ref.watch(browseYearsProvider);
    _partKeys.removeWhere((year, _) => !_years.contains(year));

    // 首次载入非空年份列表时默认落在最新年份页（index=1）；后续筛选变化时追踪原激活年份的新索引。
    if (!_hasData && _years.isNotEmpty) {
      _jumpAfterLayout(1);
    } else if (activeYear != null) {
      final index = _years.indexOf(activeYear);
      final newPage = index < 0
          ? currentPage.clamp(0, _years.length)
          : index + 1;
      if (newPage != currentPage) _jumpAfterLayout(newPage);
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          child: Row(
            children: [
              TextButton.icon(
                icon: const Icon(Icons.dashboard_outlined, size: 18),
                label: const Text('总览'),
                onPressed: () => _goToPage(0),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ValueListenableBuilder<int>(
                  valueListenable: _currentPage,
                  builder: (context, page, _) => DropdownButton<int>(
                    value: page > 0 && page <= _years.length ? page : null,
                    hint: const Text('选择年份'),
                    isExpanded: true,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (var i = 0; i < _years.length; i++)
                        DropdownMenuItem(
                          value: i + 1,
                          child: Text('${_years[i]} 年'),
                        ),
                    ],
                    onChanged: (page) {
                      if (page != null) _goToPage(page);
                    },
                  ),
                ),
              ),
              IconButton(
                tooltip: '回到顶部',
                icon: const Icon(Icons.vertical_align_top, size: 20),
                onPressed: scrollToTop,
              ),
            ],
          ),
        ),
        Expanded(
          child: PageView(
            controller: _controller,
            onPageChanged: (page) => _currentPage.value = page,
            children: [
              BrowseList(key: _allYearsKey, year: '-1'),
              ..._years.map(
                (year) => BrowseList(key: _getPartKey(year), year: year),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
