// 一次性监听 ImageProvider 解码完成并提取图像像素尺寸，集中管理流监听释放以防内存泄漏。

import 'package:flutter/widgets.dart';

/// 一次性读图尺寸加载器，统一托管多个进行中的 [ImageStreamListener] 并在完成、失败或取消时自动解绑。
///
/// 监听触发后立即移除自身并调用 `ImageInfo.dispose()` 释放底层图像句柄；
/// 回调推迟到帧后（`addPostFrameCallback`）执行，避免 `ImageCache` 同步命中时在构建阶段触发 `setState`，
/// 并通过递增代次（`_generation`）屏蔽已取消任务遗留的帧后回调。
class ImageDimensionLoader {
  final Set<VoidCallback> _cancels = {};
  int _generation = 0;

  /// 解析 [provider]，拿到有效正尺寸后于下一帧回调 [onSize]；解码出错时回调 [onError]。
  void load(
    ImageProvider provider, {
    required void Function(Size size) onSize,
    VoidCallback? onError,
  }) {
    final generation = _generation;
    final stream = provider.resolve(ImageConfiguration.empty);
    var active = true;
    late final ImageStreamListener listener;
    late final VoidCallback detach;

    detach = () {
      if (!active) return;
      active = false;
      stream.removeListener(listener);
      _cancels.remove(detach);
    };

    listener = ImageStreamListener(
      (info, _) {
        detach();
        final size = Size(
          info.image.width.toDouble(),
          info.image.height.toDouble(),
        );
        info.dispose();
        if (generation != _generation || size.width <= 0 || size.height <= 0) {
          return;
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (generation == _generation) onSize(size);
        });
      },
      onError: (_, _) {
        detach();
        if (generation != _generation || onError == null) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (generation == _generation) onError();
        });
      },
    );

    _cancels.add(detach);
    stream.addListener(listener);
  }

  /// 取消所有进行中及已排队的尺寸监听，在 `dispose` 或切换图片源时调用。
  void cancelAll() {
    _generation++;
    for (final detach in _cancels.toList()) {
      detach();
    }
  }
}
