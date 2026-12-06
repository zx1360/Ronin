// 全局轻量 SnackBar 提示工具。

import 'package:flutter/material.dart';

/// 显示单条提示信息；若 `context` 已卸载则静默忽略，默认先移除当前提示以免排队堆积。
void showSnackBar(
  BuildContext context,
  String message, {
  SnackBarAction? action,
  SnackBarBehavior? behavior,
  bool replaceCurrent = true,
  Duration duration = const Duration(seconds: 2),
}) {
  if (context.mounted) {
    final messenger = ScaffoldMessenger.of(context);
    if (replaceCurrent) messenger.removeCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        duration: duration,
        action: action,
        behavior: behavior,
      ),
    );
  }
}
