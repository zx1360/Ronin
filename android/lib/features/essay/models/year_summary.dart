// 随笔年度与全时段写作汇总模型，统计始终从随笔集合实时派生。
import 'package:torrid/features/essay/models/essay.dart';

/// 随笔年度汇总；[year] 为 `'-1'` 时代表全时段汇总，此时 [monthSummaries] 按年份分桶。
class YearSummary {
  final String year;

  final int essayCount;

  final int wordCount;

  final List<MonthSummary> monthSummaries;

  YearSummary({
    required this.year,
    this.essayCount = 0,
    this.wordCount = 0,
    List<MonthSummary>? monthSummaries,
  }) : monthSummaries = monthSummaries ?? [];

  /// 单年按月汇总，year=-1 时按年汇总；统计始终从随笔重算。
  factory YearSummary.fromEssays(String year, Iterable<Essay> essays) {
    final counts = <int, int>{};
    final words = <int, int>{};
    var essayCount = 0;
    var wordCount = 0;
    for (final essay in essays) {
      if (year != '-1' && essay.year.toString() != year) continue;
      final period = year == '-1' ? essay.year : essay.month;
      counts[period] = (counts[period] ?? 0) + 1;
      words[period] = (words[period] ?? 0) + essay.totalWordCount;
      essayCount++;
      wordCount += essay.totalWordCount;
    }
    return YearSummary(
      year: year,
      essayCount: essayCount,
      wordCount: wordCount,
      monthSummaries: [
        for (final period in counts.keys.toList()..sort())
          MonthSummary(
            month: '$period',
            essayCount: counts[period]!,
            wordCount: words[period]!,
          ),
      ],
    );
  }

  static Map<String, YearSummary> groupByYear(Iterable<Essay> essays) {
    final groups = <String, List<Essay>>{};
    for (final essay in essays) {
      groups.putIfAbsent(essay.year.toString(), () => []).add(essay);
    }
    return {
      for (final group in groups.entries)
        group.key: YearSummary.fromEssays(group.key, group.value),
    };
  }
}

/// 随笔分时段（月份或全时段下的年份）篇数与字数统计。
class MonthSummary {
  final String month;

  final int essayCount;

  final int wordCount;

  MonthSummary({required this.month, this.essayCount = 0, this.wordCount = 0});
}
