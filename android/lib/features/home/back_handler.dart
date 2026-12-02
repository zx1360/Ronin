// 首页返回键拦截组件：优先交由页面内回调消费，否则在 2 秒内双击返回退出应用。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 拦截系统返回事件，支持先关闭页内浮层再双击退出的交互约束。
class BackHandler extends StatefulWidget {
  final Widget child;

  /// 页内返回拦截回调；返回 `true` 表示事件已消费并重置退出计时。
  final bool Function()? onBack;

  const BackHandler({super.key, required this.child, this.onBack});

  static const _exitTimeout = Duration(seconds: 2);

  @override
  State<BackHandler> createState() => _BackHandlerState();
}

class _BackHandlerState extends State<BackHandler> {
  DateTime? _lastPressedTime;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) async {
        if (didPop) return;

        if (widget.onBack?.call() ?? false) {
          _lastPressedTime = null;
          return;
        }

        final now = DateTime.now();
        if (_lastPressedTime != null &&
            now.difference(_lastPressedTime!) <= BackHandler._exitTimeout) {
          await SystemChannels.platform.invokeMethod('SystemNavigator.pop');
          return;
        }

        _lastPressedTime = now;
        // displaySnackBar 未暴露 floating 样式，此处需悬浮显示以免贴底遮挡全屏背景。
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('再按一次返回键退出应用'),
            duration: BackHandler._exitTimeout,
            behavior: SnackBarBehavior.floating,
          ),
        );
      },
      child: widget.child,
    );
  }
}
