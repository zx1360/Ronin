// 个人页二级路由与列表项注册表：统一声明设置与关于页的 GoRouter 路由元信息及页面构建器。

import 'package:flutter/material.dart';
import 'package:torrid/features/profile/subpages/about/profile_about_page.dart';
import 'package:torrid/features/profile/subpages/data/data_transfer.dart';
import 'package:torrid/features/profile/subpages/network/profile_network_page.dart';
import 'package:torrid/features/profile/subpages/preferences/profile_preferences_page.dart';
import 'package:torrid/features/profile/subpages/storage/profile_storage_page.dart';

/// 个人模块二级页面的路由与导航列表项元信息。
class ProfilePageConfig {
  final String name;
  final String path;
  final String title;
  final String subtitle;
  final IconData icon;
  final WidgetBuilder builder;

  const ProfilePageConfig({
    required this.name,
    required this.path,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.builder,
  });
}

/// “设置”分组页面配置，供 GoRouter 注册与 `ProfilePage` 列表渲染共用。
final List<ProfilePageConfig> settingPages = [
  ProfilePageConfig(
    name: 'profile_preferences',
    path: 'preferences',
    title: '偏好设置',
    subtitle: '自定义偏好配置',
    icon: Icons.room_preferences,
    builder: (context) => const ProfilePreferencesPage(),
  ),
  ProfilePageConfig(
    name: 'profile_storage',
    path: 'storage',
    title: '存储设置',
    subtitle: '管理应用存储空间',
    icon: Icons.storage_outlined,
    builder: (context) => const ProfileStoragePage(),
  ),
  ProfilePageConfig(
    name: 'profile_network',
    path: 'network',
    title: '网络设置',
    subtitle: '管理网络连接',
    icon: Icons.wifi,
    builder: (context) => const ProfileNetworkPage(),
  ),
  ProfilePageConfig(
    name: 'profile_data',
    path: 'data',
    title: '数据',
    subtitle: '备份或同步',
    icon: Icons.laptop_chromebook_outlined,
    builder: (context) => const DataTransferPage(),
  ),
];

/// “关于”分组页面配置。
final List<ProfilePageConfig> aboutPages = [
  ProfilePageConfig(
    name: 'profile_about',
    path: 'about',
    title: '关于应用',
    subtitle: '阅读在线应用文档',
    icon: Icons.info,
    builder: (context) => const ProfileAboutPage(),
  ),
];
