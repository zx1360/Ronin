// 个人模块二级页面通用外框：为 GoRouter 二级设置页提供统一 AppBar 与 Scaffold 容器。

import 'package:flutter/material.dart';

/// 包裹个人模块二级内容页的通用 Scaffold 外壳。
class ProfileDetailShell extends StatelessWidget {
  final String title;
  final Widget child;
  const ProfileDetailShell({super.key, required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
      ),
      body: child,
    );
  }
}
