import 'package:uuid/uuid.dart';

const uuid = Uuid();

String generateId() => uuid.v4();

bool isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

// 日历日用本地零点，供日期比较和序列化。
DateTime dateOnly(DateTime date) => DateTime(date.year, date.month, date.day);

DateTime getTodayDate() => dateOnly(DateTime.now());

double progressFraction(num current, int total) =>
    total > 0 ? current / total : 0;

String getTodayDateString() {
  final today = getTodayDate();
  return '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
}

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
