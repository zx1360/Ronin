// 读取视频剪辑边界，按需将帧号换算为秒数。

import 'dart:convert';

/// 视频剪辑的起止秒数，留空表示参数未提供该边界。
class VideoEdit {
  const VideoEdit._(this.startSeconds, this.endSeconds);

  final double? startSeconds;
  final double? endSeconds;

  /// 摘要仅读取秒数字段。启用帧号回退时，秒数缺失或非正则按帧号除以帧率换算。
  static VideoEdit? tryParse(String? params, {bool fallbackToFrames = false}) {
    if (params == null) return null;
    double? start;
    try {
      final edit = jsonDecode(params) as Map<String, dynamic>;
      if (edit['type'] != 'video') return null;
      final fps = fallbackToFrames
          ? (edit['fps'] as num?)?.toDouble() ?? 30
          : 30;
      double? boundary(String seconds, String frames) {
        final sec = (edit[seconds] as num?)?.toDouble();
        if (!fallbackToFrames || (sec ?? 0) > 0) return sec;
        return ((edit[frames] as num?)?.toDouble() ?? 0) / (fps > 0 ? fps : 30);
      }

      start = boundary('trim_start_sec', 'trim_start_frame');
      final end = boundary('trim_end_sec', 'trim_end_frame');
      return VideoEdit._(start, end);
    } catch (_) {
      // 剪辑页在结束点解析失败时仍沿用已读取的起点。
      return fallbackToFrames && start != null ? VideoEdit._(start, null) : null;
    }
  }
}
