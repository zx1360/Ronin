// 打卡留言历史回看条目模型与排序构建函数。
import 'package:torrid/features/booklet/models/record.dart';
import 'package:torrid/features/booklet/models/style.dart';

/// 单条历史回看记录，关联其所属打卡样式（若样式缺失则回退至记录自身任务映射）。
class BookletHistoryEntry {
  final Record record;
  final Style? style;

  const BookletHistoryEntry(this.record, this.style);

  /// 已完成任务数；存在样式时仅统计该样式定义的任务。
  int get completedCount => style == null
      ? record.taskCompletion.values.where((done) => done).length
      : style!.tasks
            .where((task) => record.taskCompletion[task.id] == true)
            .length;

  /// 总任务数；样式缺失时回退为 `taskCompletion` 键数。
  int get taskCount => style?.tasks.length ?? record.taskCompletion.length;
}

/// 筛出含非空留言的打卡记录并按自然日倒序排列（同日按 `record.id` 升序稳定排序）。
List<BookletHistoryEntry> buildBookletHistory(
  List<Record> records,
  List<Style> styles, {
  String? styleId,
}) {
  final byId = {for (final style in styles) style.id: style};
  final entries = [
    for (final record in records)
      if ((styleId == null || record.styleId == styleId) &&
          record.message.trim().isNotEmpty)
        BookletHistoryEntry(record, byId[record.styleId]),
  ];
  int day(DateTime date) => date.year * 10000 + date.month * 100 + date.day;
  entries.sort((a, b) {
    final date = day(b.record.date).compareTo(day(a.record.date));
    return date != 0 ? date : a.record.id.compareTo(b.record.id);
  });
  return entries;
}
