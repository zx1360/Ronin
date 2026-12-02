// 单个画廊媒体分发视图：按 MIME 类型路由至图片/视频组件，并叠加待执行的非破坏性旋转编辑。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/features/gallery/models/image_edit.dart';
import 'package:torrid/features/gallery/models/media_asset.dart';
import 'package:torrid/features/gallery/providers/gallery_providers.dart';
import 'package:torrid/features/gallery/widgets/main_widgets/network_image_widget.dart';
import 'package:torrid/features/gallery/widgets/main_widgets/gallery_video.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

/// 单个媒体项视图（图片/视频/兜底占位）。
///
/// 会将 [rotationQuarterTurns] 与 `asset.editParams` 中的待执行旋转叠加后传递给子视图，
/// 并在存在奇数次 90° 编辑旋转时对上报的宽高比取倒数，以匹配旋转后的真实朝向。
class MediaItemView extends ConsumerWidget {
  final MediaAsset asset;
  final int rotationQuarterTurns;
  final ValueChanged<double>? onAspectRatio;

  const MediaItemView({
    super.key,
    required this.asset,
    this.rotationQuarterTurns = 0,
    this.onAspectRatio,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final storage = ref.watch(galleryStorageProvider);
    final filesRevision = ref.watch(galleryFilesRevisionProvider);
    final editedTurns = ImageEdit.parse(asset.editParams).quarterTurns;
    void reportAspect(double ratio) {
      onAspectRatio?.call(editedTurns.isOdd ? 1 / ratio : ratio);
    }

    final effectiveTurns = (rotationQuarterTurns + editedTurns) % 4;

    if (asset.isImage) {
      final apiClient = ref.watch(apiClientManagerProvider);
      final imageUrl = galleryMediaUrl(apiClient.baseUrl, asset);
      return NetworkImageWidget(
        key: ValueKey((asset.id, filesRevision)),
        imageUrl: imageUrl,
        asset: asset,
        storage: storage,
        rotationQuarterTurns: effectiveTurns,
        httpHeaders: apiClient.headers,
        onAspectRatio: reportAspect,
      );
    }

    if (asset.isVideo) {
      return GalleryVideo(
        key: ValueKey((asset.id, filesRevision)),
        asset: asset,
        storage: storage,
        quarterTurns: effectiveTurns,
        onAspectRatio: reportAspect,
      );
    }

    return Container(
      color: Colors.black,
      child: const Center(
        child: Icon(Icons.insert_drive_file, color: Colors.grey, size: 64),
      ),
    );
  }
}
