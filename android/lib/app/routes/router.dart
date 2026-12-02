// 全局 GoRouter 实例配置：以启动页 `/splash` 为冷启动入口并提供兜底错误页。

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:torrid/app/routes/routes.dart';

/// 应用唯一路由实例，负责顶层模块跳转与深度路径解析。
final GoRouter router = GoRouter(
  initialLocation: "/splash",
  routes: routes,
  errorBuilder: (context, state) =>
      Scaffold(body: Center(child: Text("页面不存在!"))),
);
