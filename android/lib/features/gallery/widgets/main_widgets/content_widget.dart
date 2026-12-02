// Gallery 主视图媒体容器：承接当前项展示、已删除项自动跳过、图片手势导航、视频浮控条与邻近原图预缓存。

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/features/gallery/models/media_asset.dart';
import 'package:torrid/features/gallery/providers/gallery_providers.dart';
import 'package:torrid/features/gallery/widgets/main_widgets/media_item_view.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

/// 媒体内容展示组件 — 纯渲染，不管理交互状态。
///
/// 职责：
/// - 根据 [rotationQuarterTurns] 和当前 asset 渲染 [MediaItemView]
/// - 在图片模式下提供左右 1/4 点击切图 + 中心单击/双击手势
/// - 在视频模式下提供浮动控制按钮
/// - 预加载附近图片网络资源
///
/// 所有交互回调（上一张/下一张/切换工具栏/旋转）由父级 [GalleryPage] 提供。
class ContentWidget extends ConsumerStatefulWidget {
  final int rotationQuarterTurns;
  final VoidCallback? onToggleBars;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback? onRotate;
  final double bottomInset;
  final void Function(String mediaId, double aspectRatio)? onAspectRatio;

  const ContentWidget({
    super.key,
    this.rotationQuarterTurns = 0,
    this.onToggleBars,
    this.onPrevious,
    this.onNext,
    this.onRotate,
    this.bottomInset = 0,
    this.onAspectRatio,
  });

  @override
  ConsumerState<ContentWidget> createState() => _ContentWidgetState();
}

class _ContentWidgetState extends ConsumerState<ContentWidget> {
  final Set<String> _precachedIds = {};
  int? _lastPrecacheIndex;

  @override
  Widget build(BuildContext context) {
    final assetsAsync = ref.watch(galleryBrowsingAssetsProvider);
    final currentIndex = ref.watch(galleryBrowsingIndexProvider);

    return assetsAsync.when(
      loading: () =>
          _buildCentered(const CircularProgressIndicator(color: Colors.white)),
      error: (e, _) => _buildError(e),
      data: (assets) => _buildData(assets, currentIndex),
    );
  }

  Widget _buildCentered(Widget child) => Container(
    color: Colors.black,
    child: Center(child: child),
  );

  Widget _buildError(Object error) => Container(
    color: Colors.black,
    child: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.error_outline, color: Colors.red, size: 48),
          const SizedBox(height: 16),
          Text(
            '加载失败: $error',
            style: const TextStyle(color: Colors.white),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),
          ElevatedButton(
            onPressed: () => ref.invalidate(mediaAssetListProvider),
            child: const Text('重试'),
          ),
        ],
      ),
    ),
  );

  Widget _buildData(List<MediaAsset> assets, int currentIndex) {
    if (assets.isEmpty) {
      return _buildCentered(
        const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.photo_library_outlined, color: Colors.grey, size: 64),
            SizedBox(height: 16),
            Text(
              '暂无媒体文件\n请在设置中下载',
              style: TextStyle(color: Colors.grey, fontSize: 16),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    // 索引越界保护
    if (currentIndex < 0 || currentIndex >= assets.length) {
      final safe = currentIndex.clamp(0, assets.length - 1);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(currentMediaAssetProvider.notifier).jumpTo(safe);
      });
      return _buildCentered(
        const CircularProgressIndicator(color: Colors.white),
      );
    }

    final currentAsset = assets[currentIndex];

    // 已删除 → 自动跳到未删除
    if (currentAsset.isDeleted) {
      final hasLive = assets.any((a) => !a.isDeleted);
      if (!hasLive) {
        return _buildCentered(
          const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.delete_outline, color: Colors.grey, size: 64),
              SizedBox(height: 16),
              Text(
                '所有文件已删除',
                style: TextStyle(color: Colors.grey, fontSize: 16),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        );
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(currentMediaAssetProvider.notifier).skipToNextNonDeleted();
        }
      });
      return _buildCentered(
        const CircularProgressIndicator(color: Colors.white),
      );
    }

    // 预加载附近图片
    if (currentAsset.isVideo) {
      _lastPrecacheIndex = null;
    } else if (_lastPrecacheIndex != currentIndex) {
      _lastPrecacheIndex = currentIndex;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _precache(assets, currentIndex);
      });
    }

    if (currentAsset.isVideo) {
      final safe = MediaQuery.paddingOf(context);
      return Padding(
        padding: EdgeInsets.fromLTRB(
          safe.left,
          safe.top,
          safe.right,
          widget.bottomInset > 0 ? widget.bottomInset : safe.bottom,
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _buildMedia(currentAsset),
            Positioned(
              top: 4,
              left: 12,
              right: 12,
              child: _buildVideoControls(assets, currentIndex),
            ),
          ],
        ),
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        _buildMedia(currentAsset),
        _buildImageGestures(assets, currentIndex),
      ],
    );
  }

  Widget _buildMedia(MediaAsset asset) => MediaItemView(
    key: ValueKey(asset.id),
    asset: asset,
    rotationQuarterTurns: widget.rotationQuarterTurns,
    onAspectRatio: (ratio) => widget.onAspectRatio?.call(asset.id, ratio),
  );

  Widget _buildImageGestures(List<MediaAsset> assets, int currentIndex) {
    final hasPrev = _hasLiveBefore(assets, currentIndex);
    final hasNext = _hasLiveAfter(assets, currentIndex);

    return LayoutBuilder(
      builder: (_, c) {
        final qw = c.maxWidth / 4;
        return Stack(
          children: [
            // 左 1/4
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: qw,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: hasPrev ? widget.onPrevious : null,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: AnimatedOpacity(
                      opacity: hasPrev ? 0.3 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: const Icon(
                        Icons.chevron_left,
                        color: Colors.white,
                        size: 40,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // 右 1/4
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: qw,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: hasNext ? widget.onNext : null,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: AnimatedOpacity(
                      opacity: hasNext ? 0.3 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: const Icon(
                        Icons.chevron_right,
                        color: Colors.white,
                        size: 40,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // 中心 — 单击切换工具栏 / 双击旋转
            Positioned(
              left: qw,
              right: qw,
              top: 0,
              bottom: 0,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: widget.onToggleBars,
                onDoubleTap: widget.onRotate,
                child: const SizedBox.expand(),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildVideoControls(List<MediaAsset> assets, int currentIndex) {
    final style = IconButton.styleFrom(
      backgroundColor: Colors.black54,
      foregroundColor: Colors.white,
      disabledBackgroundColor: Colors.black26,
      disabledForegroundColor: Colors.white38,
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        IconButton.filled(
          style: style,
          icon: const Icon(Icons.visibility_rounded),
          tooltip: '显示/隐藏工具栏',
          onPressed: widget.onToggleBars,
        ),
        IconButton.filled(
          style: style,
          icon: const Icon(Icons.skip_previous_rounded),
          tooltip: '上一个',
          onPressed: _hasLiveBefore(assets, currentIndex)
              ? widget.onPrevious
              : null,
        ),
        IconButton.filled(
          style: style,
          icon: const Icon(Icons.skip_next_rounded),
          tooltip: '下一个',
          onPressed: _hasLiveAfter(assets, currentIndex) ? widget.onNext : null,
        ),
        IconButton.filled(
          style: style,
          icon: const Icon(Icons.rotate_right_rounded),
          tooltip: '旋转',
          onPressed: widget.onRotate,
        ),
      ],
    );
  }

  bool _hasLiveBefore(List<MediaAsset> assets, int idx) {
    for (int i = idx - 1; i >= 0; i--) {
      if (!assets[i].isDeleted) return true;
    }
    return false;
  }

  bool _hasLiveAfter(List<MediaAsset> assets, int idx) {
    for (int i = idx + 1; i < assets.length; i++) {
      if (!assets[i].isDeleted) return true;
    }
    return false;
  }

  Future<void> _precache(List<MediaAsset> assets, int currentIndex) async {
    if (!mounted) return;
    final api = ref.read(apiClientManagerProvider);
    final base = api.baseUrl;
    final hdrs = api.headers;

    const before = 3, after = 5;
    final targets = <int>[];
    for (int i = currentIndex + 1, c = 0; i < assets.length && c < after; i++) {
      if (!assets[i].isDeleted) {
        targets.add(i);
        c++;
      }
    }
    for (int i = currentIndex - 1, c = 0; i >= 0 && c < before; i--) {
      if (!assets[i].isDeleted) {
        targets.add(i);
        c++;
      }
    }

    final activeIds = targets.map((i) => assets[i].id).toSet();
    _precachedIds.removeWhere((id) => !activeIds.contains(id));

    for (final i in targets) {
      if (!mounted ||
          ref.read(currentMediaAssetProvider)?.id != assets[currentIndex].id) {
        return;
      }
      final a = assets[i];
      if (_precachedIds.contains(a.id)) continue;
      _precachedIds.add(a.id);
      if (a.isImage) {
        await precacheImage(
          CachedNetworkImageProvider(galleryMediaUrl(base, a), headers: hdrs),
          context,
          onError: (_, _) => _precachedIds.remove(a.id),
        );
      }
    }
  }
}
