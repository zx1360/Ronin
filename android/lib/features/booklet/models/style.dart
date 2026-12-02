// Booklet 打卡样式（计划模板）模型，含任务列表与派生统计字段。
import 'package:json_annotation/json_annotation.dart';
import 'package:torrid/core/utils/serialization.dart';
import 'package:torrid/features/booklet/models/task.dart';
import 'package:torrid/core/utils/util.dart';

part 'style.g.dart';

/// 打卡样式定义；统计字段（`validCheckIn` 等）由本机记录实时派生，仅在快照导出时写入 JSON。
@JsonSerializable(fieldRename: FieldRename.snake)
class Style {

  final String id;

  @JsonKey(fromJson: dateFromJson, toJson: dateToJson)
  final DateTime startDate;

  final int validCheckIn;

  final int fullyDone;

  final int longestStreak;

  final int longestFullyStreak;

  final List<Task> tasks;

  final DateTime? updatedAt;

  Style({
    this.updatedAt,
    required this.id,
    required this.startDate,
    required this.validCheckIn,
    required this.fullyDone,
    required this.longestStreak,
    required this.longestFullyStreak,
    required this.tasks,
  });

  Style copyWith({
    DateTime? updatedAt,
    String? id,
    DateTime? startDate,
    int? validCheckIn,
    int? fullyDone,
    int? longestStreak,
    int? longestFullyStreak,
    List<Task>? tasks,
  }) {
    return Style(
      updatedAt: updatedAt ?? this.updatedAt,
      id: id ?? this.id,
      startDate: startDate ?? this.startDate,
      validCheckIn: validCheckIn ?? this.validCheckIn,
      fullyDone: fullyDone ?? this.fullyDone,
      longestStreak: longestStreak ?? this.longestStreak,
      longestFullyStreak: longestFullyStreak ?? this.longestFullyStreak,
      tasks: tasks ?? this.tasks,
    );
  }

  /// 创建启用日期为 [date]、所有统计归零的新打卡样式。
  factory Style.newOne(DateTime date, List<Task> tasks) {
    return Style(
      id: generateId(),
      startDate: date,
      validCheckIn: 0,
      fullyDone: 0,
      longestStreak: 0,
      longestFullyStreak: 0,
      tasks: tasks,
    );
  }

  factory Style.fromJson(Map<String, dynamic> json) => _$StyleFromJson(json);
  Map<String, dynamic> toJson() => _$StyleToJson(this);
}
