// 通用二元确认对话框封装。

import 'package:flutter/material.dart';

/// 弹出确认对话框；点击取消或外部区域返回 `false`，`danger` 为真时以错误色强调确认按钮。
Future<bool> showConfirmDialog({
  required BuildContext context,
  required String title,
  String? content,
  String confirmText = '确定',
  String cancelText = '取消',
  bool danger = false,
}) async {
  final colors = Theme.of(context).colorScheme;
  final confirm = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: content != null && content.isNotEmpty ? Text(content) : null,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text(cancelText),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          style: TextButton.styleFrom(
            foregroundColor: danger ? colors.error : colors.primary,
          ),
          child: Text(confirmText),
        ),
      ],
    ),
  );
  return confirm == true;
}
