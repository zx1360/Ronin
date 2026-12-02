// 批次下载响应模型，对应 GET /API/gallery/batch 返回的媒体、标签与关联集合。

import 'package:json_annotation/json_annotation.dart';
import 'package:torrid/features/gallery/models/media_asset.dart';
import 'package:torrid/features/gallery/models/media_tag_link.dart';
import 'package:torrid/features/gallery/models/tag.dart';

part 'batch_data.g.dart';

/// 批次下载接收响应体；服务端省略任意集合字段时反序列化为空列表。
@JsonSerializable()
class BatchData {
  @JsonKey(name: 'media_assets', defaultValue: [])
  final List<MediaAsset> medias;

  @JsonKey(name: 'tags', defaultValue: [])
  final List<Tag> tags;

  @JsonKey(name: 'media_tag_links', defaultValue: [])
  final List<MediaTagLink> links;

  const BatchData({
    required this.medias,
    required this.tags,
    required this.links,
  });

  factory BatchData.fromJson(Map<String, dynamic> json) =>
      _$BatchDataFromJson(json);

  /// 显式递归序列化嵌套模型（默认生成的 toJson 不展开子元素）。
  Map<String, dynamic> toJson() => {
        'media_assets': medias.map((media) => media.toJson()).toList(),
        'tags': tags.map((tag) => tag.toJson()).toList(),
        'media_tag_links': links.map((link) => link.toJson()).toList(),
      };
}
