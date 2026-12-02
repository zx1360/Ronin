// 漫画阅读器控制栏自动隐藏混入：管理控制栏显隐状态与 4 秒无操作自动隐藏定时器。

import 'dart:async';
import 'package:flutter/widgets.dart';

/// 为翻页与下拉阅读页提供统一的控制栏显隐切换及 4 秒自动隐藏逻辑，并在 `dispose` 时清理定时器。
mixin ControlsAutoHideMixin<T extends StatefulWidget> on State<T> {
  bool showControls = true;
  Timer? _controlsTimer;

  /// 重启 4 秒自动隐藏计时器。
  void initializeControlsTimer() {
    _controlsTimer?.cancel();
    _controlsTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted || !showControls) return;
      setState(() {
        showControls = false;
      });
    });
  }

  /// 显示控制栏并重新开始自动隐藏倒计时。
  void resetControlsTimer() {
    setState(() {
      showControls = true;
    });
    initializeControlsTimer();
  }

  /// 取消当前自动隐藏计时器（如拖动进度条期间防止控制栏突然收起）。
  void cancelControlsTimer() {
    _controlsTimer?.cancel();
    _controlsTimer = null;
  }

  @override
  void dispose() {
    cancelControlsTimer();
    super.dispose();
  }

  /// 单击阅读区域时切换控制栏显隐。
  void handleTapToggle() {
    if (showControls) {
      cancelControlsTimer();
      setState(() {
        showControls = false;
      });
    } else {
      resetControlsTimer();
    }
  }
}
