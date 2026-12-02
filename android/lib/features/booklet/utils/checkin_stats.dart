// Booklet 打卡完成度与最长连续天数纯函数统计工具，供样式统计实时派生使用。
import 'dart:math';

import 'package:torrid/core/utils/util.dart';
import 'package:torrid/features/booklet/models/record.dart';

/// 统计所有任务均已勾选（全完成）的记录天数；依赖记录任务键集非空且与所属样式一致。
int countFullyDone(List<Record> records) {
  return records
      .where((record) => record.taskCompletion.values.every((flag) => flag))
      .length;
}

/// 计算最长连续自然日天数。
///
/// 不变量：输入 [sortedDates] 必须已按自然日升序排列且不含重复日期（依赖单样式下的
/// `UNIQUE (style_id, date)` 约束）；若含重复日期，同日项不会被视为连续次日并会重置计数。
int longestConsecutiveDays(List<DateTime> sortedDates) {
  if (sortedDates.isEmpty) return 0;

  int maxStreak = 1;
  int currentStreak = 1;

  for (int i = 1; i < sortedDates.length; i++) {
    final previous = sortedDates[i - 1];
    // 使用日历分量 +1 而非加 24 小时，避免夏令时切换日产生跨日偏差。
    final next = DateTime(previous.year, previous.month, previous.day + 1);
    if (isSameDay(sortedDates[i], next)) {
      currentStreak++;
      maxStreak = max(maxStreak, currentStreak);
    } else {
      currentStreak = 1;
    }
  }
  return maxStreak;
}

/// 计算单样式下历史最长连续打卡天数（只要当日存在持久化记录即计入，不要求全完成）。
int longestStreak(List<Record> records) {
  final sortedDates = records.map((r) => dateOnly(r.date)).toList()..sort();
  return longestConsecutiveDays(sortedDates);
}

/// 计算单样式下历史最长连续“全完成”天数。
int longestFullyStreak(List<Record> records) {
  final fullyDoneDates =
      records
          .where((r) => r.taskCompletion.values.every((v) => v))
          .map((r) => dateOnly(r.date))
          .toList()
        ..sort();
  return longestConsecutiveDays(fullyDoneDates);
}
