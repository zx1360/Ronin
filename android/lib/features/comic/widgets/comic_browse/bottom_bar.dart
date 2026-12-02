// 漫画阅读器底部控制栏：提供上一章/下一章切换与页码进度条控制。

import 'package:flutter/material.dart';

/// 阅读器底部悬浮控制栏（必须作为 [Stack] 直接子节点渲染）。
///
/// [slideVal] 取值 `0.0..1.0`；传入 `-1` 表示当前章节不足两页，改显 `1/1` 文本。
class BottomControlBar extends StatelessWidget {
  final VoidCallback prevFunc;
  final VoidCallback nextFunc;
  final double slideVal;
  final ValueChanged<double> onSlideFunc;
  final VoidCallback onSlideStart;
  final VoidCallback onSlideEnd;

  const BottomControlBar({
    super.key,
    required this.prevFunc,
    required this.nextFunc,
    required this.slideVal,
    required this.onSlideFunc,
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
              onPressed: prevFunc,
              disabledColor: Colors.grey,
            ),
            if (slideVal == -1)
              const Expanded(
                child: Align(
                  alignment: Alignment.center,
                  child: Text('1/1', style: TextStyle(color: Colors.white)),
                ),
              ),
            if (slideVal != -1)
              Expanded(
                child: Slider(
                  value: slideVal,
                  onChanged: onSlideFunc,
                  onChangeStart: (_) => onSlideStart(),
                  onChangeEnd: (_) => onSlideEnd(),
                  activeColor: Colors.white,
                ),
              ),
            IconButton(
              icon: const Icon(Icons.skip_next, color: Colors.white),
              onPressed: nextFunc,
              disabledColor: Colors.grey,
            ),
          ],
        ),
      ),
    );
  }
}
