// Booklet 打卡总览页的样式选择下拉框与样式统计汇总卡片组件。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/app/theme/theme_book.dart';
import 'package:torrid/core/utils/formatters.dart';
import 'package:torrid/features/booklet/models/style.dart';
import 'package:torrid/features/booklet/providers/providers.dart';
import 'package:torrid/features/booklet/widgets/routine/overview/booklet_theme_constants.dart';

/// 打卡样式下拉选择框，选项按 `sortedStylesProvider`（开始日期倒序）排列。
class StyleDropdown extends ConsumerWidget {
  final Style? currentStyle;
  final void Function(String?) onStyleChanged;
  const StyleDropdown({
    super.key,
    required this.currentStyle,
    required this.onStyleChanged,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (currentStyle == null) {
      return Text('暂无打卡计划', style: noteSmall);
    }

    final allStyles = ref.watch(sortedStylesProvider);
    return LimitedBox(
      maxHeight: dropdownMaxHeight,
      child: DropdownButtonFormField<String>(
        initialValue: currentStyle!.id,
        items: allStyles.map((style) {
          final startDateStr = formatCnDate(style.startDate);
          return DropdownMenuItem<String>(
            value: style.id,
            child: Text(
              '$startDateStr 打卡计划',
              style: noteText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          );
        }).toList(),
        onChanged: onStyleChanged,
        decoration: InputDecoration(
          labelText: '选择打卡计划',
          labelStyle: noteSmall,
          border: const OutlineInputBorder(
            borderSide: BorderSide(color: noteBorderColor),
            borderRadius: BorderRadius.all(Radius.circular(8)),
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 8,
          ),
        ),
        style: noteText,
        icon: const Icon(Icons.keyboard_arrow_down, color: AppTheme.primary),
        iconSize: 20,
        isExpanded: true,
        dropdownColor: AppTheme.surfaceWarm,
        menuMaxHeight: dropdownMaxHeight,
      ),
    );
  }
}

/// 渲染统计网格中的单个“标题 + 数值”条目。
Widget buildStatItem(String title, String value) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(title, style: noteSmall),
      const SizedBox(height: 2),
      Text(
        value,
        style: noteText,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    ],
  );
}

/// 展示当前选中样式的当前连续天数徽章与四项核心打卡统计（有效打卡、全完成、最长连续与最长全完成）。
class CompactStyleOverview extends ConsumerWidget {
  final Style? currentStyle;
  const CompactStyleOverview({super.key, required this.currentStyle});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (currentStyle == null) return const SizedBox.shrink();

    final currentStreak = ref.watch(currentStreakProvider(currentStyle!.id));

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.surfaceWarm,
        border: Border.all(color: noteBorderColor),
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          BoxShadow(
            color: Colors.brown.withAlpha(20),
            blurRadius: 2,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('打卡计划概览', style: noteTitle),
              const Spacer(),
              if (currentStreak > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: currentStreak >= 7
                        ? Colors.orange.shade100
                        : Colors.amber.shade50,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: currentStreak >= 7
                          ? Colors.orange.shade400
                          : Colors.amber.shade300,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.local_fire_department,
                        size: 14,
                        color: currentStreak >= 7
                            ? Colors.deepOrange
                            : Colors.orange,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        '连续 $currentStreak 天',
                        style: noteSmall.copyWith(
                          fontWeight: FontWeight.w600,
                          color: currentStreak >= 7
                              ? Colors.deepOrange.shade700
                              : Colors.orange.shade800,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const Divider(color: noteBorderColor, height: 12, thickness: 0.8),

          GridView.count(
            physics: const NeverScrollableScrollPhysics(),
            shrinkWrap: true,
            padding: EdgeInsets.only(top: 5, left: 5, right: 5),
            crossAxisCount: 2,
            crossAxisSpacing: 12,
            mainAxisSpacing: 8,
            childAspectRatio: 4,
            children: [
              buildStatItem('有效打卡', '${currentStyle!.validCheckIn} 天'),
              buildStatItem('全完成', '${currentStyle!.fullyDone} 次'),
              buildStatItem('最长连续', '${currentStyle!.longestStreak} 天'),
              buildStatItem('最长全完成', '${currentStyle!.longestFullyStreak} 天'),
            ],
          ),
        ],
      ),
    );
  }
}
