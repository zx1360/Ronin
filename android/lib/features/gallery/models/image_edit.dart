// 图片非破坏性编辑参数模型，负责解析、裁切边界收敛与 JSON 序列化。

import 'dart:convert';
import 'dart:ui';

/// 图片编辑意图；裁切区域使用未旋转原图的像素坐标，[rotation] 为逆时针 90° 倍数角度。
class ImageEdit {
  final int rotation;
  final Rect? crop;

  const ImageEdit({this.rotation = 0, this.crop});

  /// 解析 `edit_params` JSON；非 `type == 'image'` 或格式非法时回退为空编辑。
  factory ImageEdit.parse(String? value) {
    try {
      final json = jsonDecode(value!) as Map<String, dynamic>;
      if (json['type'] != 'image') return const ImageEdit();
      final rotation = ((json['rotation'] as num?)?.toInt() ?? 0) % 360;
      final edges = [
        'crop_left',
        'crop_top',
        'crop_right',
        'crop_bottom',
      ].map((key) => (json[key] as num?)?.toDouble()).toList();
      return ImageEdit(
        rotation: rotation % 90 == 0 ? rotation : 0,
        crop: edges.every((v) => v != null && v.isFinite)
            ? Rect.fromLTRB(edges[0]!, edges[1]!, edges[2]!, edges[3]!)
            : null,
      );
    } catch (_) {
      return const ImageEdit();
    }
  }

  /// 换算为 Flutter `RotatedBox` 使用的顺时针 90° 步数。
  int get quarterTurns => (4 - rotation ~/ 90) % 4;

  /// 将裁切框收敛到原图尺寸内；无效或过小（<1px）时回退为整图。
  Rect cropFor(Size size) {
    final full = Offset.zero & size;
    if (crop == null) return full;
    final clipped = crop!.intersect(full);
    return clipped.width >= 1 && clipped.height >= 1 ? clipped : full;
  }

  /// 编码为服务端约定 JSON；无旋转且未裁切时返回 null 以清除 `edit_params`。
  String? encode(Size size) {
    final rect = cropFor(size);
    final cropped = rect != (Offset.zero & size);
    if (rotation == 0 && !cropped) return null;
    return jsonEncode({
      'type': 'image',
      'rotation': rotation,
      if (cropped) ...{
        'crop_left': rect.left.round(),
        'crop_top': rect.top.round(),
        'crop_right': rect.right.round(),
        'crop_bottom': rect.bottom.round(),
      },
    });
  }
}
