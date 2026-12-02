// 树状标签领域模型，对应服务端 tags 与本机 gallery_tags 表。

import 'package:json_annotation/json_annotation.dart';

part 'tag.g.dart';

/// 画廊标签节点，通过 [parentId] 构成多级树并缓存服务端维护的 [fullPath] 与计数。
@JsonSerializable(fieldRename: FieldRename.snake)
class Tag {
  final String id;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String name;

  /// 父标签 ID，根级标签为 null。
  final String? parentId;

  /// 服务端派生的 `/` 分隔完整路径（如 `Family/2023/Xmas`）。
  final String? fullPath;

  /// 快捷标签标记（服务端持久化，随标签列表同步下发）。
  @JsonKey(defaultValue: false)
  final bool isFavorite;

  /// 服务端统计的直接关联未删除媒体数，本地保留最近同步值。
  @JsonKey(defaultValue: 0)
  final int mediaCount;

  const Tag({
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    required this.name,
    this.parentId,
    this.fullPath,
    this.isFavorite = false,
    this.mediaCount = 0,
  });

  Tag copyWith({
    String? id,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? name,
    String? parentId,
    String? fullPath,
    bool? isFavorite,
    int? mediaCount,
    bool clearParentId = false,
  }) {
    return Tag(
      id: id ?? this.id,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      name: name ?? this.name,
      parentId: clearParentId ? null : (parentId ?? this.parentId),
      fullPath: fullPath ?? this.fullPath,
      isFavorite: isFavorite ?? this.isFavorite,
      mediaCount: mediaCount ?? this.mediaCount,
    );
  }

  bool get isRoot => parentId == null;

  /// 根据 [fullPath] 路径段数估算的层级深度（从 1 开始）。
  int get depth => fullPath?.split('/').length ?? 1;

  factory Tag.fromJson(Map<String, dynamic> json) => _$TagFromJson(json);

  Map<String, dynamic> toJson() => _$TagToJson(this);
}
