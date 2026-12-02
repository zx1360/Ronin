// Booklet 每日打卡记录模型，负责与 JSON 同步契约的序列化映射。
import 'package:json_annotation/json_annotation.dart';
import 'package:torrid/features/booklet/models/style.dart';
import 'package:torrid/features/booklet/models/task.dart';
import 'package:torrid/core/models/mood.dart';
import 'package:torrid/core/utils/serialization.dart';
import 'package:torrid/core/utils/util.dart';

part 'record.g.dart';

/// 某个打卡样式在单日内的完成情况、心情与留言记录；`updatedAt` 用作乐观锁与同步版本。
@JsonSerializable(fieldRename: FieldRename.snake)
class Record {

  final String id;

  final String styleId;

  @JsonKey(fromJson: dateFromJson, toJson: dateToJson)
  late final DateTime date;

  String message;

  /// 任务 ID 到完成状态的映射，键集合须与所属 [Style.tasks] 完全一致。
  late final Map<String, bool> taskCompletion;

  @MoodTypeConverter()
  MoodType? mood;

  final DateTime? updatedAt;

  Record({
    this.updatedAt,
    required this.id,
    required this.styleId,
    required this.date,
    required this.message,
    required this.taskCompletion,
    this.mood,
  });

  /// 返回副本；传入 `clearMood: true` 可显式清空心情字段。
  Record copyWith({
    DateTime? updatedAt,
    String? id,
    String? styleId,
    DateTime? date,
    String? message,
    Map<String, bool>? taskCompletion,
    MoodType? mood,
    bool clearMood = false,
  }) {
    return Record(
      updatedAt: updatedAt ?? this.updatedAt,
      id: id ?? this.id,
      styleId: styleId ?? this.styleId,
      date: date ?? this.date,
      message: message ?? this.message,
      taskCompletion: Map.of(taskCompletion ?? this.taskCompletion),
      mood: clearMood ? null : (mood ?? this.mood),
    );
  }

  /// 为指定 [style] 与 [date] 构造全部任务未勾选、未落盘的空白记录草稿。
  factory Record.empty({required Style style, required DateTime date}) {
    final Map<String, bool> taskCompletion = {};
    for (Task task in style.tasks) {
      taskCompletion.addAll({task.id: false});
    }
    return Record(
      id: generateId(),
      styleId: style.id,
      date: date,
      message: "",
      taskCompletion: taskCompletion,
    );
  }

  factory Record.fromJson(Map<String, dynamic> json) => _$RecordFromJson(json);
  Map<String, dynamic> toJson() => _$RecordToJson(this);
}
