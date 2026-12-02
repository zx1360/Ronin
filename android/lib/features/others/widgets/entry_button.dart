// 「其他」页子模块入口模型与卡片按钮组件；子页按约定经 Navigator.push 压栈进入。

import 'package:flutter/material.dart';

/// 「其他」页单个子功能的展示元数据与目标页构建器。
class PageItem {
  final String label;
  final IconData icon;
  final String description;
  final WidgetBuilder builder;

  PageItem({
    required this.label,
    required this.icon,
    required this.description,
    required this.builder,
  });
}

/// 展示 [PageItem] 并通过 `Navigator.push` 打开对应子功能页面的入口卡片。
class PageEntryButton extends StatelessWidget {
  final PageItem pageItem;

  const PageEntryButton({super.key, required this.pageItem});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: pageItem.builder),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(pageItem.icon, size: 32, color: theme.primaryColor),
              const SizedBox(height: 8),
              Text(pageItem.label, style: theme.textTheme.titleMedium),
              const SizedBox(height: 6),
              Text(
                pageItem.description,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
