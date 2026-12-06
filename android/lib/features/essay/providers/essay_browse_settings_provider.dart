// 随笔浏览排序与标签筛选状态管理（包含/排除标签及隐藏子树显隐开关）。
import 'dart:math';

import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'essay_browse_settings_provider.g.dart';

/// 随笔浏览排序方式。
enum SortType { ascending, descending, random }

/// 单个筛选标签的匹配范围：含整棵子树或仅直接挂载该标签。
enum LabelFilterMode { subtree, direct }

/// 浏览页筛选与排序配置快照。
class BrowseSettings {
  final SortType sortType;
  final int randomSeed;
  final Map<String, LabelFilterMode> selectedLabels;
  final Map<String, LabelFilterMode> excludedLabels;
  final bool showHidden;

  const BrowseSettings({
    this.sortType = SortType.descending,
    this.randomSeed = 0,
    this.selectedLabels = const {},
    this.excludedLabels = const {},
    this.showHidden = false,
  });

  BrowseSettings copyWith({
    SortType? sortType,
    int? randomSeed,
    Map<String, LabelFilterMode>? selectedLabels,
    Map<String, LabelFilterMode>? excludedLabels,
    bool? showHidden,
  }) => BrowseSettings(
    sortType: sortType ?? this.sortType,
    randomSeed: randomSeed ?? this.randomSeed,
    selectedLabels: selectedLabels ?? this.selectedLabels,
    excludedLabels: excludedLabels ?? this.excludedLabels,
    showHidden: showHidden ?? this.showHidden,
  );

  bool get hasFilters =>
      selectedLabels.isNotEmpty || excludedLabels.isNotEmpty || showHidden;
}

/// 维护浏览页排序与筛选状态；包含与排除标签集合互斥。
@riverpod
class BrowseManager extends _$BrowseManager {
  @override
  BrowseSettings build() => const BrowseSettings();

  void setSortType(SortType sortType) => state = state.copyWith(
    sortType: sortType,
    randomSeed: sortType == SortType.random ? Random().nextInt(1 << 31) : null,
  );

  /// 切换隐藏随笔显示状态；关闭时自动剔除已选中的隐藏子树筛选条件。
  void setShowHidden(bool value, Set<String> hiddenIds) {
    state = state.copyWith(
      showHidden: value,
      selectedLabels: value
          ? null
          : (Map.of(state.selectedLabels)
              ..removeWhere((id, _) => hiddenIds.contains(id))),
      excludedLabels: value
          ? null
          : (Map.of(state.excludedLabels)
              ..removeWhere((id, _) => hiddenIds.contains(id))),
    );
  }

  /// 循环切换某标签在包含/排除集合中的筛选模式：有子标签时按「子树 → 仅直接 → 取消」轮转，无子标签时两态切换。
  void toggleLabel(
    String id, {
    required bool hasChildren,
    required bool exclude,
  }) {
    final included = Map.of(state.selectedLabels);
    final excluded = Map.of(state.excludedLabels);
    final current = exclude ? excluded : included;
    switch (current[id]) {
      case null:
        (exclude ? included : excluded).remove(id);
        current[id] = hasChildren
            ? LabelFilterMode.subtree
            : LabelFilterMode.direct;
      case LabelFilterMode.subtree:
        current[id] = LabelFilterMode.direct;
      case LabelFilterMode.direct:
        current.remove(id);
    }
    state = state.copyWith(selectedLabels: included, excludedLabels: excluded);
  }

  void removeLabel(String id, {required bool exclude}) {
    state = exclude
        ? state.copyWith(
            excludedLabels: Map.of(state.excludedLabels)..remove(id),
          )
        : state.copyWith(
            selectedLabels: Map.of(state.selectedLabels)..remove(id),
          );
  }

  void clearFilters() => state = state.copyWith(
    selectedLabels: {},
    excludedLabels: {},
    showHidden: false,
  );
}
