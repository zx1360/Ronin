// 绘制图片裁切框、外部遮罩和编辑网格。

import 'package:flutter/material.dart';

class CropOverlayPainter extends CustomPainter {
  const CropOverlayPainter(this.rect) : _preview = false;
  const CropOverlayPainter.preview(this.rect) : _preview = true;

  final Rect rect;
  final bool _preview;

  @override
  void paint(Canvas canvas, Size size) {
    final mask = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(rect);
    canvas.drawPath(
      mask,
      Paint()..color = _preview ? Colors.black45 : Colors.black54,
    );
    canvas.drawRect(
      rect,
      Paint()
        ..color = _preview ? Colors.white54 : Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = _preview ? 1.5 : 2,
    );
    if (_preview) return;
    final grid = Paint()
      ..color = Colors.white38
      ..strokeWidth = 0.5;
    for (var i = 1; i < 3; i++) {
      final x = rect.left + rect.width * i / 3,
          y = rect.top + rect.height * i / 3;
      canvas.drawLine(Offset(x, rect.top), Offset(x, rect.bottom), grid);
      canvas.drawLine(Offset(rect.left, y), Offset(rect.right, y), grid);
    }
  }

  @override
  bool shouldRepaint(CropOverlayPainter oldDelegate) =>
      oldDelegate.rect != rect || oldDelegate._preview != _preview;
}
