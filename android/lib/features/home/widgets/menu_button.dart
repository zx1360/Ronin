// 首页侧边菜单导航项数据模型与交互按钮组件。

import 'package:flutter/material.dart';
import 'package:torrid/app/theme/theme_book.dart';

/// 侧边菜单单项元信息，[route] 对应 GoRouter 命名路由名。
class HomeMenuItem {
  final String name;
  final IconData icon;
  final String route;

  const HomeMenuItem({
    required this.name,
    required this.icon,
    required this.route,
  });
}

/// 侧边菜单中的单个导航按钮，点击后以 [HomeMenuItem.route] 回调上层跳转。
class MenuButton extends StatelessWidget {
  final HomeMenuItem info;
  final ValueChanged<String> onSelect;
  final Color? textColor;
  final Color? highlightColor;

  const MenuButton({
    super.key,
    required this.info,
    required this.onSelect,
    this.textColor,
    this.highlightColor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final defaultTextColor = textColor ?? AppTheme.onSurface;
    final defaultHighlightColor =
        highlightColor ?? AppTheme.primaryContainer.withAlpha(51);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => onSelect(info.route),
        splashColor: AppTheme.primary.withAlpha(51),
        highlightColor: defaultHighlightColor,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          height: 58,
          alignment: Alignment.centerLeft,
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: defaultTextColor.withAlpha(26),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Icon(
                  info.icon,
                  color: defaultTextColor.withAlpha(230),
                  size: 22,
                ),
              ),
              const SizedBox(width: 18),
              Text(
                info.name,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: defaultTextColor,
                  fontSize: 16.5,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 0.3,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
