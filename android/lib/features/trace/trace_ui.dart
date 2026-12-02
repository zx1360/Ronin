// 时迹模块视觉主题（纸墨森绿配色）、通用容器组件、错误映射与二次确认弹窗。

import 'package:flutter/material.dart';
import 'package:torrid/core/modals/snack_bar.dart';

const traceInk = Color(0xff24322b);
const traceForest = Color(0xff305746);
const tracePaper = Color(0xfff7f6f0);
const traceLine = Color(0xffdedfd4);
const tracePanel = Color(0xfffffffb);

/// 基于宿主主题派生时迹专用主题，隔离全局主题色以免子页与弹窗风格割裂。
ThemeData traceTheme(ThemeData base) {
  final colors = ColorScheme.fromSeed(seedColor: traceForest).copyWith(
    primary: traceForest,
    primaryContainer: const Color(0xffe3ebdf),
    onPrimaryContainer: traceInk,
    surface: tracePaper,
    surfaceContainer: tracePanel,
    onSurface: traceInk,
    onSurfaceVariant: const Color(0xff596258),
    outlineVariant: traceLine,
  );
  return base.copyWith(
    colorScheme: colors,
    scaffoldBackgroundColor: tracePaper,
    canvasColor: tracePaper,
    textTheme: base.textTheme.apply(
      bodyColor: traceInk,
      displayColor: traceInk,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: tracePaper,
      foregroundColor: traceInk,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: traceInk,
        fontSize: 21,
        fontWeight: FontWeight.w700,
      ),
    ),
    dialogTheme: const DialogThemeData(backgroundColor: tracePanel),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
    ),
    textButtonTheme: const TextButtonThemeData(),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: tracePanel,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: traceLine),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
    ),
  );
}

/// 创建套用 [traceTheme] 的子页面路由，确保独立推栈页与时迹主壳样式一致。
MaterialPageRoute<T> traceRoute<T>(Widget page) => MaterialPageRoute<T>(
  builder: (context) => Theme(data: traceTheme(Theme.of(context)), child: page),
);

/// 时迹模块统一描边圆角卡片容器。
class TracePanel extends StatelessWidget {
  const TracePanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.color = tracePanel,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color color;

  @override
  Widget build(BuildContext context) => Material(
    color: color,
    shape: RoundedRectangleBorder(
      side: const BorderSide(color: traceLine),
      borderRadius: BorderRadius.circular(20),
    ),
    clipBehavior: Clip.antiAlias,
    child: Padding(padding: padding, child: child),
  );
}

/// 将已规范化的 `#RRGGBB` 场景色值解析为不透明 [Color]。
Color traceSceneColor(String hex) =>
    Color(0xff000000 | int.parse(hex.substring(1), radix: 16));

/// 用于场景/状态标识的纯色圆点指示器。
class TraceDot extends StatelessWidget {
  const TraceDot(this.color, {super.key, this.size = 9});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// 将领域抛出的 `StateError`/`ArgumentError` 直接暴露为用户提示，其他异常折叠为通用重试文案。
String traceError(Object error) => switch (error) {
  StateError(:final message) => message,
  ArgumentError(:final message) => '$message',
  _ => '操作未完成，请重试。',
};

/// 执行异步写操作，捕获异常后经 [displaySnackBar] 展示映射后的错误文案。
Future<void> traceAction(
  BuildContext context,
  Future<void> Function() action,
) async {
  try {
    await action();
  } catch (error) {
    if (context.mounted) displaySnackBar(context, traceError(error));
  }
}

/// 弹出时迹主题风格的二次确认对话框（默认按破坏性操作着色主按钮）。
Future<bool> confirmTraceDiscard(
  BuildContext context,
  String title,
  String message, {
  String action = '丢弃',
  bool destructive = true,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => Theme(
        data: traceTheme(Theme.of(context)),
        child: AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('返回'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              style: destructive
                  ? FilledButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                    )
                  : null,
              child: Text(action),
            ),
          ],
        ),
      ),
    ) ??
    false;
