// 全局轻量 SnackBar 提示工具。

import 'package:flutter/material.dart';

/// 显示单条提示信息；若 `context` 已卸载则静默忽略，展示前会先移除当前未消失的旧提示以免排队堆积。
void displaySnackBar(
  BuildContext context,
  String message, {
  SnackBarAction? action,
  Duration duration = const Duration(seconds: 2),
}) {
  if (context.mounted) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.removeCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        duration: duration,
        action: action,
      ),
    );
  }
}
