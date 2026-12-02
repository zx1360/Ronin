// 漫画章节元数据模型：映射 Monarch 章节接口与本地 `comic.json` 索引。

import 'package:json_annotation/json_annotation.dart';
import 'package:torrid/core/utils/util.dart';

part 'chapter_info.g.dart';

/// 漫画章节信息（按 snake_case 与服务端接口及本地索引互转）。
@JsonSerializable(fieldRename: FieldRename.snake)
class ChapterInfo {
  final String id;

  final String comicId;

  final int chapterIndex;

  final String dirName;

  /// 图片路径与宽高元数据，每项键为 `path`、`width`、`height`。
  @JsonKey(defaultValue: [])
  final List<Map<String, dynamic>> images;

  final int imageCount;

  ChapterInfo({
    required this.id,
    required this.comicId,
    required this.chapterIndex,
    required this.dirName,
    required this.images,
    int? imageCount,
  }) : imageCount = imageCount ?? images.length;
  ChapterInfo.newOne({
    required this.comicId,
    required this.chapterIndex,
    required this.dirName,
    required this.images,
    int? imageCount,
  }) : id = generateId(),
       imageCount = imageCount ?? images.length;

  ChapterInfo copyWith({
    String? id,
    String? comicId,
    int? chapterIndex,
    String? dirName,
    List<Map<String, dynamic>>? images,
    int? imageCount,
  }) {
    return ChapterInfo(
      id: id ?? this.id,
      comicId: comicId ?? this.comicId,
      chapterIndex: chapterIndex ?? this.chapterIndex,
      dirName: dirName ?? this.dirName,
      // 必须显式重建为 Map<String, dynamic>：直接 cast 时元素仍是原始 Map，
      // 后续按 Map<String, dynamic> 读写会抛类型错误。
      images:
          images?.map((e) => Map<String, dynamic>.from(e)).toList() ??
          this.images,
      imageCount: imageCount ?? images?.length ?? this.imageCount,
    );
  }

  factory ChapterInfo.fromJson(Map<String, dynamic> json) =>
      _$ChapterInfoFromJson(json);
  Map<String, dynamic> toJson() => _$ChapterInfoToJson(this);
}
