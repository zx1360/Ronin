// 个人页分组容器组件：为一组导航列表项提供统一的分组标题与纵向排布。

import 'package:flutter/material.dart';

/// 带分组标题的个人中心列表项容器。
class SectionTile extends StatelessWidget {
  final String title;
  final List<Widget> children;
  const SectionTile({super.key, required this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 16, top: 16, bottom: 8),
          child: Text(
            title,
            style: TextStyle(fontSize: 14, color: Colors.grey[500]),
          ),
        ),
        ...children,
      ],
    );
  }
}
