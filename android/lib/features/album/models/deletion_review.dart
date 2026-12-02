// 推荐删除复核模型：近重复图片分组与 AI 低价值候选分页结果。

import 'package:torrid/features/gallery/models/media_asset.dart';

/// 近重复分组内的单条媒体索引（ID 与相对路径）。
typedef DuplicateMedia = ({String id, String path});

/// AI 低价值删图候选条目及服务端给出的推荐理由。
typedef DeletionCandidate = ({MediaAsset asset, String reason});

/// 服务端感知哈希聚类产出的近重复图片分组。
class AlbumDuplicateGroup {
  const AlbumDuplicateGroup(this.distance, this.media);

  factory AlbumDuplicateGroup.fromJson(Map<String, dynamic> json) {
    final ids = (json['media_ids'] as List).cast<String>();
    final paths = (json['files'] as List).cast<String>();
    return AlbumDuplicateGroup(json['distance'] as int, [
      for (var i = 0; i < ids.length; i++) (id: ids[i], path: paths[i]),
    ]);
  }

  /// 组内图片的最大感知哈希汉明距离。
  final int distance;
  final List<DuplicateMedia> media;
}

/// 低价值候选列表分页快照与服务端清理任务队列进度。
class AlbumCleanupResults {
  AlbumCleanupResults.fromJson(Map<String, dynamic> json)
    : candidates = [
        for (final row in (json['items'] as List).cast<Map<String, dynamic>>())
          (
            asset: MediaAsset.fromJson(row['asset'] as Map<String, dynamic>),
            reason: row['reason'] as String,
          ),
      ],
      nextOffset = json['next_offset'] as int,
      hasMore = json['has_more'] == true,
      paused = json['paused'] == true,
      enabled = json['enabled'] == true,
      pending = json['queue']['pending'] as int,
      running = json['queue']['running'] as int,
      done = json['queue']['done'] as int,
      failed = json['queue']['failed'] as int;

  final List<DeletionCandidate> candidates;
  final int nextOffset;
  final bool hasMore;
  final bool paused;
  final bool enabled;
  final int pending;
  final int running;
  final int done;
  final int failed;
}
