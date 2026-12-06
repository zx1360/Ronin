// 根 MaterialApp 外壳：绑定书卷主题与全局 GoRouter 路由配置。

import 'package:flutter/material.dart';

import 'package:torrid/app/theme/theme_book.dart';
import 'package:torrid/app/routes/router.dart';

/// Torrid 应用根组件。
class TorridApp extends StatelessWidget {
  const TorridApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      debugShowCheckedModeBanner: false,
      title: "torrid",
      theme: AppTheme.bookTheme(),

      routerConfig: router,
    );
  }
}
