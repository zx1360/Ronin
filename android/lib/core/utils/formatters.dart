// 日期、星期与数量的显示格式化函数。

import 'package:intl/intl.dart';

final _dotDate = DateFormat('yyyy.MM.dd');
final _cnDate = DateFormat('yyyy年MM月dd日');
final _cnDateShort = DateFormat('yyyy年M月d日');
final _cnMonth = DateFormat('yyyy年MM月');
final _cnMonthDay = DateFormat('MM月dd日');
final _cnDateTime = DateFormat('yyyy年MM月dd日 HH:mm');
final _shortDateTime = DateFormat('MM-dd HH:mm');

String formatDotDate(DateTime date) => _dotDate.format(date);

String formatCnDate(DateTime date) => _cnDate.format(date);

String formatCnDateShort(DateTime date) => _cnDateShort.format(date);

String formatCnMonth(DateTime date) => _cnMonth.format(date);

String formatCnMonthDay(DateTime date) => _cnMonthDay.format(date);

String formatCnDateTime(DateTime date) => _cnDateTime.format(date);

String formatShortDateTime(DateTime date) => _shortDateTime.format(date);

String formatWeekdayCn(int weekday) =>
    const ['周一', '周二', '周三', '周四', '周五', '周六', '周日'][weekday - 1];

String formatCompactCount(int number) {
  if (number >= 10000) {
    return '${(number / 10000).toStringAsFixed(1)}万';
  }
  return number.toString();
}
