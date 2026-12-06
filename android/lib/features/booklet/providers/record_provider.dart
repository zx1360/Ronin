// Booklet 打卡记录查询与派生统计 Provider（按样式筛选、当日查找、任务次数、当前连续天数与可选日期范围）。
import 'package:flutter/material.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:torrid/features/booklet/models/record.dart';
import 'package:torrid/features/booklet/models/style.dart';
import 'package:torrid/features/booklet/providers/booklet_stream_providers.dart';
import 'package:torrid/features/booklet/providers/style_provider.dart';
import 'package:torrid/core/utils/util.dart';

part 'record_provider.g.dart';

/// 返回属于 [styleId] 的全部打卡记录，按 `date` 降序排列。
@riverpod
List<Record> recordsByStyleId(Ref ref, String styleId) {
  final allRecords = ref.watch(allRecordsProvider);
  return allRecords.where((item) => item.styleId == styleId).toList()
    ..sort((a, b) => b.date.compareTo(a.date));
}

/// 在当前最新样式下查找 [targetDate] 对应自然日的打卡记录；无样式或无记录时返回 `null`。
@riverpod
Record? recordByDate(Ref ref, {required DateTime targetDate}) {
  final todayStyle = ref.watch(latestStyleProvider);
  if (todayStyle == null) return null;

  final allRecords = ref.watch(allRecordsProvider);
  return allRecords
      .where(
        (item) =>
            item.styleId == todayStyle.id && isSameDay(item.date, targetDate),
      )
      .firstOrNull;
}

/// 统计 [styleId] 下各任务的累计完成次数，仅保留属于该样式定义的任务 ID。
@riverpod
Map<String, int> allTaskCompletionCounts(Ref ref, String styleId) {
  final records = ref.watch(recordsByStyleIdProvider(styleId));
  final style = ref.watch(styleByIdProvider(styleId));

  if (style == null) return {};

  final Map<String, int> counts = {};
  for (final task in style.tasks) {
    counts[task.id] = 0;
  }

  for (final record in records) {
    for (final entry in record.taskCompletion.entries) {
      if (entry.value == true && counts.containsKey(entry.key)) {
        counts[entry.key] = counts[entry.key]! + 1;
      }
    }
  }

  return counts;
}

/// 截至今天或昨天的连续打卡天数；若这两天均无打卡记录则归零。
@riverpod
int currentStreak(Ref ref, String styleId) {
  final currentRecords = ref.watch(recordsByStyleIdProvider(styleId));
  if (currentRecords.isEmpty) return 0;

  final currentDates = currentRecords.map((r) => dateOnly(r.date)).toSet();
  final todayDate = getTodayDate();
  final yesterdayDate = DateTime(
    todayDate.year,
    todayDate.month,
    todayDate.day - 1,
  );

  final hasTodayRecord = currentDates.contains(todayDate);
  final hasYesterdayRecord = currentDates.contains(dateOnly(yesterdayDate));

  if (!hasTodayRecord && !hasYesterdayRecord) return 0;

  int streak = 0;
  DateTime currentDate = hasTodayRecord ? todayDate : yesterdayDate;
  while (currentDates.contains(dateOnly(currentDate))) {
    streak++;
    currentDate = DateTime(
      currentDate.year,
      currentDate.month,
      currentDate.day - 1,
    );
  }
  return streak;
}

/// 计算日期选择器可选范围：起点为该样式最早记录日期（无记录或晚于今日则取今日），终点为今日。
@riverpod
DateTimeRange? styleDateRange(Ref ref, {required Style? style}) {
  if (style == null) return null;

  final today = getTodayDate();
  final firstRecord = ref.watch(recordsByStyleIdProvider(style.id)).lastOrNull;
  final earliest = firstRecord == null ? today : dateOnly(firstRecord.date);
  return DateTimeRange(
    start: earliest.isAfter(today) ? today : earliest,
    end: today,
  );
}
