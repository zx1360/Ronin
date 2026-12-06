// Booklet 日常打卡页的任务勾选卡片，展示配图、标题/描述及完成复选框。
import 'package:flutter/material.dart';
import 'package:torrid/core/widgets/file_img_builder/file_img_builder.dart';

/// 打卡页单条任务项组件，勾选后为标题与描述添加删除线并触发 [onToggle]。
class TaskWidget extends StatelessWidget {
  const TaskWidget({
    super.key,
    required this.title,
    required this.description,
    required this.imagePath,
    this.completed = false,
    required this.onToggle,
  });
  final String title;
  final String description;
  final String imagePath;
  final bool completed;

  /// 完成状态切换回调（复选框值可能为 null）
  final ValueChanged<bool?> onToggle;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.yellow.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.yellow.shade200),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: FileImageBuilder(relativeImagePath: imagePath),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.yellow.shade800,
                    decoration: completed ? TextDecoration.lineThrough : null,
                    decorationThickness: 2.5,
                    decorationColor: Colors.grey[500],
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  description,
                  overflow: TextOverflow.visible,
                  style: TextStyle(
                    color: Colors.grey.shade700,
                    fontSize: 14,
                    decoration: completed ? TextDecoration.lineThrough : null,
                    decorationThickness: 2.0,
                    decorationColor: Colors.grey[400],
                  ),
                ),
              ],
            ),
          ),
          Transform.scale(
            scale: 1.2,
            child: Checkbox(
              value: completed,
              onChanged: (value) {
                onToggle(value);
              },
              activeColor: Colors.yellow.shade600,
              checkColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
