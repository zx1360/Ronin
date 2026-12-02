// 通用心情选择与只读展示组件：供打卡记录与随笔编辑/浏览复用。

import 'package:flutter/material.dart';
import 'package:torrid/core/models/mood.dart';

/// 可选心情横向选择器：再次点击当前已选心情时以 `null` 取消选择，[compact] 为 `true` 时隐藏文字标签。
class MoodSelector extends StatelessWidget {
  final MoodType? selectedMood;
  final ValueChanged<MoodType?> onMoodChanged;
  final bool compact;
  final double iconSize;

  const MoodSelector({
    super.key,
    required this.selectedMood,
    required this.onMoodChanged,
    this.compact = false,
    this.iconSize = 28,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: MoodType.values.map((mood) {
        final isSelected = selectedMood == mood;
        return GestureDetector(
          onTap: () {
            if (isSelected) {
              onMoodChanged(null);
            } else {
              onMoodChanged(mood);
            }
          },
          child: Tooltip(
            message: mood.description,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              margin: EdgeInsets.symmetric(horizontal: compact ? 4 : 6),
              padding: EdgeInsets.all(compact ? 6 : 8),
              decoration: BoxDecoration(
                color: isSelected
                    ? mood.color.withAlpha(51)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(compact ? 8 : 12),
                border: isSelected
                    ? Border.all(color: mood.color, width: 2)
                    : null,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    mood.emoji,
                    style: TextStyle(fontSize: iconSize),
                  ),
                  if (!compact) ...[
                    const SizedBox(height: 4),
                    Text(
                      mood.label,
                      style: TextStyle(
                        fontSize: 10,
                        color: isSelected ? mood.color : Colors.grey[500],
                        fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}

/// 心情只读展示组件；[mood] 为 `null` 时折叠为 `SizedBox.shrink()`。
class MoodDisplay extends StatelessWidget {
  final MoodType? mood;
  final double iconSize;
  final bool showLabel;

  const MoodDisplay({
    super.key,
    required this.mood,
    this.iconSize = 20,
    this.showLabel = false,
  });

  @override
  Widget build(BuildContext context) {
    if (mood == null) {
      return const SizedBox.shrink();
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          mood!.emoji,
          style: TextStyle(fontSize: iconSize),
        ),
        if (showLabel) ...[
          const SizedBox(width: 4),
          Text(
            mood!.label,
            style: TextStyle(
              fontSize: 12,
              color: mood!.color,
            ),
          ),
        ],
      ],
    );
  }
}
