// 个人中心首页：展示用户资料卡片及“设置”“关于”二级页面导航入口。

import 'package:flutter/material.dart';
import 'package:torrid/features/profile/datas/nav_tile_datas.dart';
import 'package:torrid/features/profile/widgets/nav_tile.dart';
import 'package:torrid/features/profile/widgets/section_tile.dart';
import 'package:torrid/features/profile/widgets/user_tile.dart';

/// 个人模块主入口页面。
class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          '个人',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w500),
        ),
        elevation: 1,
      ),

      body: ListView(
        children: [
          UserTile(),

          SectionTile(
            title: "设置",
            children: settingPages
                .map((c) => NavTile(context: context, config: c))
                .toList(),
          ),

          SectionTile(
            title: "关于",
            children: aboutPages
                .map((c) => NavTile(context: context, config: c))
                .toList(),
          ),

          const SizedBox(height: 20),
        ],
      ),
    );
  }
}
