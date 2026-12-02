// Booklet 打卡样式内的单个任务项模型。
import 'package:json_annotation/json_annotation.dart';
import 'package:torrid/core/utils/util.dart';

part 'task.g.dart';

/// 打卡样式中的单项任务定义，`image` 为用户媒体目录相对路径（无配图时为空串）。
@JsonSerializable(fieldRename: FieldRename.snake)
class Task {

  final String id;

  final String title;

  final String description;

  final String image;

  Task({
    required this.id,
    required this.title,
    required this.description,
    required this.image,
  });

  /// 创建自动分配新 ID 的任务项。
  Task.noId({
    required this.title,
    required this.description,
    required this.image,
  }): id=generateId();

  factory Task.fromJson(Map<String, dynamic> json) => _$TaskFromJson(json);
  Map<String, dynamic> toJson() => _$TaskToJson(this);
}
