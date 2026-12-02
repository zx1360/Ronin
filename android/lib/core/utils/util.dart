// 跨模块通用的 UUID、日期、路径文件名、列表分块与可读格式化工具。

import 'package:torrid/core/utils/serialization.dart';
import 'package:uuid/uuid.dart';

const uuid = Uuid();

/// 生成随机 UUID v4 字符串。
String generateId() => uuid.v4();

/// 判断两个时间是否落在同一本地日历日。
bool isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// 截断到当前本地日历日零点，供日期比较与 `yyyy-MM-dd` 序列化。
DateTime dateOnly(DateTime date) => DateTime(date.year, date.month, date.day);

/// 返回今天的本地零点日期。
DateTime getTodayDate() => dateOnly(DateTime.now());

/// 计算安全进度比例，分母非正时返回 0。
double progressFraction(num current, int total) =>
    total > 0 ? current / total : 0;

/// 返回今天的本地日历日字符串（`yyyy-MM-dd`）。
String getTodayDateString() => dateToJson(getTodayDate());

/// 格式化字节大小（B / KB / MB / GB）。
String formatFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// 提取跨平台路径的文件名（同时处理 `/` 与 `\`）。
String fileNameOf(String rawPath) {
  final idx = rawPath.lastIndexOf(RegExp(r'[/\\]'));
  return idx >= 0 ? rawPath.substring(idx + 1) : rawPath;
}

/// 将列表按固定大小切分为连续分块。
Iterable<List<T>> chunks<T>(List<T> items, int size) sync* {
  for (var i = 0; i < items.length; i += size) {
    final end = i + size > items.length ? items.length : i + size;
    yield items.sublist(i, end);
  }
}

/// 格式化时长为 `MM:SS` 或 `H:MM:SS`。
String formatDuration(Duration duration) {
  final totalSeconds = duration.inSeconds.clamp(0, 1 << 30);
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
}

/// 格式化本地日期时间 `yyyy-MM-dd HH:mm`（可选带秒）。
String formatDateTime(DateTime date, {bool withSeconds = false}) {
  final local = date.toLocal();
  String pad(int v) => v.toString().padLeft(2, '0');
  final base =
      '${local.year}-${pad(local.month)}-${pad(local.day)} '
      '${pad(local.hour)}:${pad(local.minute)}';
  return withSeconds ? '$base:${pad(local.second)}' : base;
}
