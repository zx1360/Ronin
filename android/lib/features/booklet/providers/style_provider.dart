// Booklet 打卡样式查询与排序 Provider。
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:torrid/features/booklet/models/style.dart';
import 'package:torrid/features/booklet/providers/booklet_stream_providers.dart';

part 'style_provider.g.dart';

/// 按 [styleId] 查找附带派生统计的打卡样式，不存在时返回 `null`。
@riverpod
Style? styleById(Ref ref, String styleId) {
  final allStyles = ref.watch(allStylesProvider);
  return allStyles.where((style) => style.id == styleId).firstOrNull;
}

/// 返回按 [sortedStyles] 排序规则排在首位的最新打卡样式。
@riverpod
Style? latestStyle(Ref ref) {
  return ref.watch(sortedStylesProvider).firstOrNull;
}

/// 按 `startDate` 降序返回全部样式；同日按 `updatedAt` 降序、再按 `id` 升序稳定排序。
@riverpod
List<Style> sortedStyles(Ref ref) {
  final allStyles = ref.watch(allStylesProvider);
  return List<Style>.of(allStyles)..sort((a, b) {
    final date = b.startDate.compareTo(a.startDate);
    if (date != 0) return date;
    final version = (b.updatedAt?.millisecondsSinceEpoch ?? 0).compareTo(
      a.updatedAt?.millisecondsSinceEpoch ?? 0,
    );
    return version != 0 ? version : a.id.compareTo(b.id);
  });
}
