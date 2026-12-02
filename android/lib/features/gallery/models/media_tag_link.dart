// 媒体与标签的多对多关联值对象，对应服务端 media_tag_links 与本机 gallery_media_tag_links 表。

import 'package:json_annotation/json_annotation.dart';

part 'media_tag_link.g.dart';

/// 媒体-标签关联项，以 `(mediaId, tagId)` 联合判等。
@JsonSerializable(fieldRename: FieldRename.snake)
class MediaTagLink {
  final String mediaId;
  final String tagId;

  const MediaTagLink({
    required this.mediaId,
    required this.tagId,
  });

  factory MediaTagLink.fromJson(Map<String, dynamic> json) =>
      _$MediaTagLinkFromJson(json);

  Map<String, dynamic> toJson() => _$MediaTagLinkToJson(this);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MediaTagLink &&
          runtimeType == other.runtimeType &&
          mediaId == other.mediaId &&
          tagId == other.tagId;

  @override
  int get hashCode => mediaId.hashCode ^ tagId.hashCode;
}
