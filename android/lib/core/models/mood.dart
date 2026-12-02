// 心情枚举及其 JSON 转换器，供打卡与随笔模块共用。

import 'package:flutter/material.dart';
import 'package:json_annotation/json_annotation.dart';

/// 心情类型及其对应的展示 emoji、主题色与文案。
enum MoodType {
  happy('🥳', Colors.amber, '开心', '心情愉快'),
  calm('😌', Colors.teal, '平静', '心情平和'),
  sad('😢', Colors.blueGrey, '难过', '有点低落'),
  angry('😤', Colors.redAccent, '生气', '有点烦躁'),
  tired('😴', Colors.indigo, '疲惫', '感到疲惫');

  const MoodType(this.emoji, this.color, this.label, this.description);

  final String emoji;
  final Color color;
  final String label;
  final String description;
}

/// 心情枚举 JSON 转换器：按枚举名序列化，反序列化遇到未知值时降级为 [MoodType.calm]。
class MoodTypeConverter implements JsonConverter<MoodType?, String?> {
  const MoodTypeConverter();

  @override
  MoodType? fromJson(String? json) {
    if (json == null) return null;
    return MoodType.values.firstWhere(
      (e) => e.name == json,
      orElse: () => MoodType.calm,
    );
  }

  @override
  String? toJson(MoodType? object) => object?.name;
}
