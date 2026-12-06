// 个人中心二级页通用的分组标题与卡片容器。

import 'package:flutter/material.dart';
import 'package:torrid/app/theme/theme_book.dart';
import 'package:torrid/core/constants/spacing.dart';

class ProfileSectionCard extends StatelessWidget {
  const ProfileSectionCard({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.trailing,
    this.contentPadding = EdgeInsets.zero,
  });

  final String title;
  final List<Widget> children;
  final String? subtitle;
  final Widget? trailing;
  final EdgeInsetsGeometry contentPadding;

  @override
  Widget build(BuildContext context) {
    final heading = Text(
      title,
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        color: AppTheme.primary,
      ),
    );
    final subtitle = this.subtitle;
    final trailing = this.trailing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(
            left: AppSpacing.sm,
            bottom: subtitle == null ? AppSpacing.sm : AppSpacing.xs,
          ),
          child: trailing == null
              ? heading
              : Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [heading, trailing],
                ),
        ),
        if (subtitle != null)
          Padding(
            padding: const EdgeInsets.only(
              left: AppSpacing.sm,
              bottom: AppSpacing.sm,
            ),
            child: Text(
              subtitle,
              style: TextStyle(fontSize: 12, color: AppTheme.onSurfaceVariant),
            ),
          ),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: contentPadding,
            child: Column(children: children),
          ),
        ),
      ],
    );
  }
}
