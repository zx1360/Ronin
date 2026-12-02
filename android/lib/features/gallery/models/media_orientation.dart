// 按宽高比滞回阈值决定媒体视图的顺时针旋转步数（0 竖屏 / 1 横屏）。

/// 根据媒体宽高比计算推荐的 `quarterTurns`（0 或 1）。
///
/// 在 `[0.8, 1.25]` 滞回区间内保持 [currentTurns]，避免接近正方形媒体反复切屏。
int mediaOrientationTurns(double aspectRatio, int currentTurns) {
  if (!aspectRatio.isFinite || aspectRatio <= 0) return currentTurns;
  if (aspectRatio > 1.25) return 1;
  if (aspectRatio < 0.8) return 0;
  return currentTurns;
}
