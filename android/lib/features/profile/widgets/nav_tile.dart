// 个人页导航列表项组件：按 ProfilePageConfig 渲染条目并跳转对应命名路由。

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:torrid/features/profile/datas/nav_tile_datas.dart';

/// 个人中心单条设置/关于导航项，点击时透传标题并跳转到目标二级页。
class NavTile extends StatelessWidget {
  final BuildContext context;
  final ProfilePageConfig config;
  const NavTile({super.key, required this.context, required this.config});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0xFFEEEEEE), width: 1)),
      ),
      child: ListTile(
        leading: Icon(config.icon, color: Colors.grey[600]),
        title: Text(config.title, style: const TextStyle(fontSize: 16)),
        subtitle: Text(
          config.subtitle,
          style: TextStyle(fontSize: 12, color: Colors.grey[600]),
        ),
        trailing: const Icon(
          Icons.arrow_forward_ios,
          size: 18,
          color: Colors.grey,
        ),
        onTap: () =>
            context.pushNamed(config.name, extra: {'title': config.title}),
        minLeadingWidth: 24,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      ),
    );
  }
}
