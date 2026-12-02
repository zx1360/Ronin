// 「其他」扩展功能聚合页：按系统字体缩放自适应栅格尺寸展示子模块入口。

import 'package:flutter/material.dart';
import 'package:torrid/features/others/widgets/entry_button.dart';
import 'package:torrid/features/others/widgets/pages_data.dart';

/// 扩展功能集合页面，子页面入口由 [OtherPagesData.pages] 提供。
class OthersPage extends StatelessWidget {
  const OthersPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('其他')),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: GridView.extent(
          // 字体放大超过阈值时加宽卡片并增高行距，避免说明文案截断。
          maxCrossAxisExtent: MediaQuery.textScalerOf(context).scale(14) > 20
              ? 500
              : 260,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          mainAxisExtent: MediaQuery.textScalerOf(context).scale(14) > 20
              ? 220
              : 160,
          children: OtherPagesData.pages
              .map((page) => PageEntryButton(pageItem: page))
              .toList(),
        ),
      ),
    );
  }
}
