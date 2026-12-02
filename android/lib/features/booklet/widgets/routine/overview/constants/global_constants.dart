// Booklet 打卡概览、日历与新建样式弹窗共用的配色、字样及日期格式常量。
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:torrid/app/theme/theme_book.dart';

/// 单个打卡样式允许配置的最大任务数（与存储层 `BookletStore.createStyle` 校验保持一致）。
const int maxTaskCount = 5;

/// 样式选择下拉框的最大展开高度。
const double dropdownMaxHeight = 200;

/// 打卡日历按完成状态索引（0..5）对应的单元格底色：
/// 0=无记录，1=全完成，2..5=未完成 1..4 项及以上（单任务筛选时未完成映射为 5）。
const List<Color> checkInColors = [
  AppTheme.primaryContainer,
  AppTheme.secondary,
  Color(0xFFC4E17F),
  Color(0xFFFFE066),
  Color(0xFFFFAB91),
  Color(0xFFEF5350),
];

/// 日历单元格右上角的打卡留言圆点颜色。
const Color messageMarkerColor = AppTheme.primary;

/// 概览卡片、日历格与表单边框使用的暖米色（与 `AppTheme.outline` 略有色差，保留原值）。
const Color noteBorderColor = Color(0xFFD4C8B8);

/// 概览辅助说明与日历星期表头使用的柔和棕色。
const Color noteMutedColor = Color(0xFF8B7355);

final TextStyle noteText = TextStyle(
  color: AppTheme.onSurface,
  fontSize: 14,
);
final TextStyle noteTitle = TextStyle(
  color: AppTheme.primary,
  fontSize: 16,
  fontWeight: FontWeight.bold,
);
final TextStyle noteSmall = TextStyle(
  color: noteMutedColor,
  fontSize: 12,
);

final DateFormat fullDateFormatter = DateFormat('yyyy年MM月dd日 EEEE');
final DateFormat dateFormatter = DateFormat('yyyy年MM月dd日');
final DateFormat monthFormatter = DateFormat('yyyy年MM月');
final DateFormat dayFormatter = DateFormat('d');
