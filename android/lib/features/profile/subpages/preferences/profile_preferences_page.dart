// 偏好设置入口页：聚合背景图片与座右铭等个性化外观配置导航项。

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'package:torrid/app/theme/theme_book.dart';
import 'package:torrid/core/constants/spacing.dart';
import 'package:torrid/features/profile/widgets/profile_section_card.dart';

/// 个人模块“偏好设置”二级页面。
class ProfilePreferencesPage extends StatelessWidget {
  const ProfilePreferencesPage({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.md),
      children: [
        ProfileSectionCard(
          title: '外观设置',
          children: [
            _buildSettingTile(
              context: context,
              icon: Icons.image_outlined,
              title: '背景图片',
              subtitle: '设置主页和侧边栏背景图',
              onTap: () => context.pushNamed('profile_background'),
            ),
            _buildSettingTile(
              context: context,
              icon: Icons.format_quote_outlined,
              title: '座右铭',
              subtitle: '管理侧边栏显示的座右铭',
              onTap: () => context.pushNamed('profile_motto'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
      ],
    );
  }

  Widget _buildSettingTile({
    required BuildContext context,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return ListTile(
      leading: Icon(icon, color: AppTheme.primary),
      title: Text(title),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          fontSize: 12,
          color: AppTheme.onSurfaceVariant,
        ),
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}
