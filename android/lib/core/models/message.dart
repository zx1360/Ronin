// 随笔附言（留言）数据模型，与后端 JSON 契约双向序列化。

import 'package:json_annotation/json_annotation.dart';
import 'package:torrid/core/utils/serialization.dart';

part 'message.g.dart';

/// 随笔附言记录；`timestamp` 按 UTC 绝对时刻序列化，`updated_at` 缺省时不输出。
@JsonSerializable(fieldRename: FieldRename.none)
class Message {

  @JsonKey(fromJson: dateTimeFromJson, toJson: dateTimeToJson)
  final DateTime timestamp;

  final String content;

  @JsonKey(name: 'updated_at', includeIfNull: false)
  final DateTime? updatedAt;

  Message({required this.timestamp, required this.content, this.updatedAt});

  factory Message.fromJson(Map<String, dynamic> json) =>
      _$MessageFromJson(json);
  Map<String, dynamic> toJson() => _$MessageToJson(this);
}
