// 标签树行内紧凑型图标点击控件（带 Tooltip 与可调内边距），供标签抽屉与标签列表页共用。

import 'package:flutter/material.dart';

/// 紧凑图标按钮（带 Tooltip），用于标签树行内的星标与展开/收起触发器。
class TagIconTap extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback? onTap;
  final double padding;

  const TagIconTap({
    super.key,
    required this.icon,
    required this.color,
    required this.tooltip,
    this.onTap,
    this.padding = 6,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: EdgeInsets.all(padding),
          child: Icon(icon, size: 18, color: color),
        ),
      ),
    );
  }
}
