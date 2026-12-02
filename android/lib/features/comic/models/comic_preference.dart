// 单部漫画的本机阅读进度与阅读模式偏好模型。

/// 记录指定漫画上次阅读章节下标与翻页/下拉阅读模式（`false` 为下拉阅读）。
class ComicPreference {
  const ComicPreference({
    required this.comicId,
    this.chapterIndex = 0,
    this.flipReading = false,
  });

  final String comicId;
  final int chapterIndex;
  final bool flipReading;
}
