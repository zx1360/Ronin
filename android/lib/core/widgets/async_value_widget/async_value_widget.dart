// 通用异步与页面状态视图：封装 Riverpod AsyncValue 分支渲染，并提供标准错误页与空状态页。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 将 Riverpod [AsyncValue] 统一映射为数据视图、加载指示器或带可选重试按钮的 [ErrorView]。
///
/// 默认 [skipLoadingOnRefresh] 为 `true`，刷新已有数据时保留旧界面避免闪烁。
class AsyncValueWidget<T> extends StatelessWidget {
  final AsyncValue<T> asyncValue;
  final Widget Function(T data) dataBuilder;
  final String Function(Object error)? errorMessage;
  final VoidCallback? onRetry;
  final bool skipLoadingOnRefresh;

  const AsyncValueWidget({
    super.key,
    required this.asyncValue,
    required this.dataBuilder,
    this.errorMessage,
    this.onRetry,
    this.skipLoadingOnRefresh = true,
  });

  @override
  Widget build(BuildContext context) {
    return asyncValue.when(
      skipLoadingOnRefresh: skipLoadingOnRefresh,
      data: dataBuilder,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, _) => ErrorView(
        message: errorMessage?.call(error) ?? '$error',
        onRetry: onRetry,
      ),
    );
  }
}

/// 通用错误状态视图（带可选重试按钮）。
class ErrorView extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;
  final Color? textColor;

  const ErrorView({
    super.key,
    required this.message,
    this.onRetry,
    this.textColor,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 48, color: Colors.red[300]),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(color: textColor),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('重试'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 通用空状态视图。
class EmptyStateView extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  const EmptyStateView({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: muted.withValues(alpha: 0.6)),
            const SizedBox(height: 12),
            Text(title, style: TextStyle(fontSize: 15, color: muted)),
            if (subtitle != null) ...[
              const SizedBox(height: 6),
              Text(
                subtitle!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: muted),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 16), action!],
          ],
        ),
      ),
    );
  }
}
