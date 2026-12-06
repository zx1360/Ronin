// 通用二元确认对话框封装。

import 'package:flutter/material.dart';

/// 弹出确认对话框；点击取消或外部区域返回 `false`，`danger` 为真时以错误色强调确认按钮。
Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  String? content,
  String confirmText = '确定',
  String cancelText = '取消',
  bool danger = false,
  bool filledConfirm = false,
  ThemeData Function(ThemeData)? dialogTheme,
}) async {
  final colors = Theme.of(context).colorScheme;
  final confirm = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      void confirm() => Navigator.pop(dialogContext, true);

      final theme = Theme.of(dialogContext);
      final dialog = AlertDialog(
        title: Text(title),
        content: content != null && (content.isNotEmpty || filledConfirm)
            ? Text(content)
            : null,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(cancelText),
          ),
          if (filledConfirm)
            FilledButton(
              onPressed: confirm,
              style: danger
                  ? FilledButton.styleFrom(
                      backgroundColor: theme.colorScheme.error,
                    )
                  : null,
              child: Text(confirmText),
            )
          else
            TextButton(
              onPressed: confirm,
              style: TextButton.styleFrom(
                foregroundColor: danger ? colors.error : colors.primary,
              ),
              child: Text(confirmText),
            ),
        ],
      );
      return dialogTheme == null
          ? dialog
          : Theme(data: dialogTheme(theme), child: dialog);
    },
  );
  return confirm == true;
}
