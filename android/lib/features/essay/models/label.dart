// 随笔层级标签模型，包含固定隐藏根标签常量与跨端同步 JSON 映射。
import 'package:json_annotation/json_annotation.dart';
import 'package:torrid/core/utils/util.dart';

part 'label.g.dart';

/// 随笔标签节点，通过 [parentId] 构成树形层级；[essayCount] 为派生统计值。
@JsonSerializable(fieldRename: FieldRename.snake)
class Label {

  final String id;

  final String name;

  @JsonKey(defaultValue: 0)
  final int essayCount;

  final String? parentId;

  /// 内置隐藏根标签的固定 UUID，跨端约定不可移动或改名。
  static const hiddenId = '00000000-0000-4000-8000-000000000001';

  final DateTime? updatedAt;

  Label({
    this.updatedAt,
    required this.id,
    required this.name,
    required this.essayCount,
    this.parentId,
  });

  /// 匹配固定隐藏 ID 或同名根级隐藏标签（兼容未迁移到固定 ID 的数据）。
  bool get isHiddenRoot => id == hiddenId || (name == '隐藏' && parentId == null);

  Label copyWith({
    DateTime? updatedAt,
    String? id,
    String? name,
    int? essayCount,
    String? parentId,
    bool clearParent = false,
  }) {
    return Label(
      updatedAt: updatedAt ?? this.updatedAt,
      id: id ?? this.id,
      name: name ?? this.name,
      essayCount: essayCount ?? this.essayCount,
      parentId: clearParent ? null : (parentId ?? this.parentId),
    );
  }

  factory Label.newOne(String name, {String? parentId}) {
    return Label(
      id: generateId(),
      name: name,
      essayCount: 0,
      parentId: parentId,
    );
  }

  factory Label.hidden() => Label(id: hiddenId, name: '隐藏', essayCount: 0);

  factory Label.fromJson(Map<String, dynamic> json) => _$LabelFromJson(json);
  Map<String, dynamic> toJson() => _$LabelToJson(this);
}
