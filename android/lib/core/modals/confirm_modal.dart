import 'dart:async';

import 'package:flutter/material.dart';

/// 通用确认对话框；返回是否确认，并可选在确认后直接执行 [confirmFunc]。
Future<bool> showConfirmDialog({
  required BuildContext context,
  required String title,
  String? content,
  String confirmText = '确定',
  String cancelText = '取消',
  bool danger = false,
  FutureOr<void> Function()? confirmFunc,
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
  if (confirm == true) {
    if (confirmFunc != null) await confirmFunc();
    return true;
  }
  return false;
}
