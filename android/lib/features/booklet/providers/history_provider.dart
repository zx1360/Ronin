// Booklet 历史留言回看列表派生 Provider。
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/features/booklet/models/history_entry.dart';
import 'package:torrid/features/booklet/providers/booklet_stream_providers.dart';

part 'history_provider.g.dart';

/// 异步聚合含非空留言的历史回看条目；传入 [styleId] 时仅返回该样式下的记录。
@riverpod
Future<List<BookletHistoryEntry>> bookletHistory(
  Ref ref, {
  String? styleId,
}) async {
  final records = ref.watch(recordStreamProvider.future);
  final styles = ref.watch(styleStreamProvider.future);
  return buildBookletHistory(await records, await styles, styleId: styleId);
}
