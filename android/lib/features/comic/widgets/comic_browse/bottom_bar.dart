// 漫画阅读器底部控制栏：提供上一章/下一章切换与页码进度条控制。

import 'package:flutter/material.dart';

/// 阅读器底部悬浮控制栏（必须作为 [Stack] 直接子节点渲染）。
///
/// [currentPage] 取值 `0.0..1.0`；传入 `-1` 表示当前章节不足两页，改显 `1/1` 文本。
class BottomControlBar extends StatelessWidget {
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final double currentPage;
  final ValueChanged<double> onSeek;
  final VoidCallback onSlideStart;
  final VoidCallback onSlideEnd;

  const BottomControlBar({
    super.key,
    required this.onPrevious,
    required this.onNext,
    required this.currentPage,
    required this.onSeek,
    required this.onSlideStart,
    required this.onSlideEnd,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned(
      bottom: 0,
      left: 0,
      right: 0,
      child: Container(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(context).padding.bottom,
          left: 12,
          right: 12,
          top: 16,
        ),
        color: Colors.black54,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.max,
          children: [
            IconButton(
              icon: const Icon(Icons.skip_previous, color: Colors.white),
              onPressed: onPrevious,
              disabledColor: Colors.grey,
            ),
            if (currentPage == -1)
              const Expanded(
                child: Align(
                  alignment: Alignment.center,
                  child: Text('1/1', style: TextStyle(color: Colors.white)),
                ),
              ),
            if (currentPage != -1)
              Expanded(
                child: Slider(
                  value: currentPage,
                  onChanged: onSeek,
                  onChangeStart: (_) => onSlideStart(),
                  onChangeEnd: (_) => onSlideEnd(),
                  activeColor: Colors.white,
                ),
              ),
            IconButton(
              icon: const Icon(Icons.skip_next, color: Colors.white),
              onPressed: onNext,
              disabledColor: Colors.grey,
            ),
          ],
        ),
      ),
    );
  }
}
