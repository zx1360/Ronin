// Booklet 日常打卡页顶部统计概览栏：展示当前样式的累计打卡、全通天数与当前连续天数。
import 'package:flutter/material.dart';
import 'package:torrid/features/booklet/models/style.dart';
import 'package:torrid/features/booklet/widgets/routine/topbar/stat_item.dart';

/// 打卡页顶部汇总横幅；[style] 为空时展示“点击以新建样式”引导文案。
class Topbar extends StatelessWidget {
  const Topbar({super.key, required this.style, required this.latestStreak});

  final Style? style;
  final int latestStreak;

  @override
  Widget build(BuildContext context) {
    final current = style;

    return Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
      decoration: BoxDecoration(
        color: Colors.yellow.shade100,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.yellow.shade200.withValues(alpha: 0.3),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: current == null
          ? Center(
              child: Text(
                '点击以新建样式',
                style: TextStyle(
                  color: Colors.grey[700],
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                ),
              ),
            )
          : Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                StatItem(
                  label: '累计打卡',
                  value: '${current.validCheckIn}天',
                  icon: Icons.calendar_today,
                ),
                StatItem(
                  label: '全通天数',
                  value: '${current.fullyDone}天',
                  icon: Icons.star,
                ),
                StatItem(
                  label: '当前连续',
                  value: '$latestStreak天',
                  icon: Icons.fireplace,
                ),
              ],
            ),
    );
  }
}
