// 随笔标签树节点及跨端同步映射，统一隐藏根标签的识别规则。
import 'package:json_annotation/json_annotation.dart';
import 'package:torrid/core/utils/util.dart';

part 'label.g.dart';

/// [parentId] 指向父标签，[essayCount] 由随笔关联派生。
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

  /// ID 为固定隐藏 UUID，或位于顶级且名称为 `隐藏`，即视为隐藏根。
  bool get isHiddenRoot => id == hiddenId || (name == '隐藏' && parentId == null);

  /// 复制标签，传入 [clearParent] 可将节点移到顶级。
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

  /// 为新标签生成 ID，可挂到指定父节点。
  factory Label.newOne(String name, {String? parentId}) {
    return Label(
      id: generateId(),
      name: name,
      essayCount: 0,
      parentId: parentId,
    );
  }

  /// 按跨端约定创建内置隐藏根节点。
  factory Label.hidden() => Label(id: hiddenId, name: '隐藏', essayCount: 0);

  factory Label.fromJson(Map<String, dynamic> json) => _$LabelFromJson(json);
  Map<String, dynamic> toJson() => _$LabelToJson(this);
}
