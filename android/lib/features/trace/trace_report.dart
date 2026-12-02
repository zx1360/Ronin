// 时迹回顾聚合报表：按时间范围与场景/事项/标签过滤历史会话，计算交集时长、分类分布与趋势分桶。

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:torrid/core/services/storage/app_database.dart';
import 'package:torrid/features/trace/trace_data.dart';
import 'package:torrid/features/trace/trace_timing.dart';

/// 回顾页筛选条件三元组（场景、事项、标签；均为 `null` 表示不过滤）。
typedef TraceFilters = ({String? scene, String? item, String? tag});

/// 筛选条件中代表「仅记录场景、未绑定事项」的哨兵值。
const traceNoItem = '-';

/// 回顾页单次聚合结果：总时长、明细行、降序分类分布与趋势柱状分桶。
class TraceReport {
  const TraceReport(this.total, this.rows, this.distribution, this.buckets);

  final int total;
  final List<({TraceSession session, int duration, DateTime day})> rows;
  final List<MapEntry<String, int>> distribution;
  final List<TraceBucket> buckets;

  /// 按时间范围 [range]（闭区间自然日；`null` 表示全量历史）与 [filters] 聚合 [data.history]。
  ///
  /// 跨范围边界的会话仅统计落入 `[from, until)` 内的交集时长，分组日期也裁剪到 `max(from, startedMs)`；
  /// 未选场景时按回顾场景统计分布，选定场景后下钻按事项统计分布。
  factory TraceReport.build(
    TraceData data,
    DateTimeRange? range,
    TraceFilters filters,
    DateTime today,
  ) {
    final from = range?.start.millisecondsSinceEpoch;
    final until = range == null
        ? null
        : traceDay(range.end, 1).millisecondsSinceEpoch;
    final buckets = _buckets(range, today);
    final distribution = <String, int>{};
    final rows = <({TraceSession session, int duration, DateTime day})>[];
    var total = 0;
    for (final session in data.history) {
      final sceneId = data.historySceneFor(session.sceneId).id;
      if ((filters.scene != null && sceneId != filters.scene) ||
          (filters.item != null &&
              (session.itemId ?? traceNoItem) != filters.item) ||
          (filters.tag != null &&
              !data.tagsFor(session).contains(filters.tag))) {
        continue;
      }
      final start = session.startedMs;
      final end = session.endedMs!;
      if (until != null && start >= until) continue;
      // 排除恰好结束在范围左边界的非零时长会话，同时保留零时长且起止点落在左边界的记录。
      if (from != null && (end < from || (end == from && start < end))) {
        continue;
      }
      final duration = traceOverlap(session, from ?? start, until ?? end);
      total += duration;
      rows.add((
        session: session,
        duration: duration,
        day: traceDay(traceDate(math.max(from ?? start, start))),
      ));
      final key = filters.scene == null
          ? sceneId
          : session.itemId ?? traceNoItem;
      distribution.update(
        key,
        (value) => value + duration,
        ifAbsent: () => duration,
      );
      for (final bucket in buckets) {
        bucket.duration += traceOverlap(session, bucket.start, bucket.end);
      }
    }
    return TraceReport(
      total,
      rows,
      distribution.entries.toList()..sort((a, b) => b.value.compareTo(a.value)),
      buckets,
    );
  }

  static List<TraceBucket> _buckets(DateTimeRange? range, DateTime today) {
    if (range == null) {
      // 全量范围默认展示截至当月的近 6 个自然月趋势。
      return [
        for (var offset = -5; offset <= 0; offset++)
          TraceBucket(
            DateTime(today.year, today.month + offset),
            DateTime(today.year, today.month + offset + 1),
            'M月',
          ),
      ];
    }
    // 使用 UTC 日历日计算天数，避免本地夏令时切换导致 23/25 小时日偏差。
    DateTime utcDay(DateTime date) =>
        DateTime.utc(date.year, date.month, date.day);
    final days = utcDay(range.end).difference(utcDay(range.start)).inDays + 1;
    if (days == 1) {
      return [
        for (var hour = 0; hour < 24; hour += 4)
          TraceBucket(
            DateTime(
              range.start.year,
              range.start.month,
              range.start.day,
              hour,
            ),
            DateTime(
              range.start.year,
              range.start.month,
              range.start.day,
              hour + 4,
            ),
            'HH',
          ),
      ];
    }
    final step = (days / 7).ceil();
    return [
      for (var i = 0; i < days; i += step)
        TraceBucket(
          traceDay(range.start, i),
          traceDay(range.start, math.min(days, i + step)),
          'M.d',
        ),
    ];
  }
}

/// 趋势图单个左闭右开时间分桶 `[start, end)`（Unix 毫秒）。
class TraceBucket {
  TraceBucket(DateTime from, DateTime until, String format)
    : start = from.millisecondsSinceEpoch,
      end = until.millisecondsSinceEpoch,
      label = DateFormat(format).format(from);

  final int start;
  final int end;
  final String label;
  int duration = 0;
}
