// 新建打卡样式表单中的单个任务输入项状态模型与渲染函数。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:torrid/app/theme/theme_book.dart';
import 'package:torrid/features/booklet/widgets/routine/overview/constants/global_constants.dart';

/// 持有单条待创建任务的输入控制器与本地暂存图片路径，宿主销毁或删除项时须调用 [dispose]。
class NewTask {
  final titleCtrl = TextEditingController();
  final descCtrl = TextEditingController();
  String imagePath = '';

  void dispose() {
    titleCtrl.dispose();
    descCtrl.dispose();
  }
}

/// 渲染第 [index] 项待创建任务的标题/描述输入框、配图预览及删除按钮。
Widget inputItem({
  required NewTask task,
  required int index,
  required VoidCallback onDelete,
  required VoidCallback onSelectImage,
}) {
  return Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      border: Border.all(color: noteBorderColor),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: task.titleCtrl,
          style: noteText,
          decoration: InputDecoration(
            labelText: '任务${index + 1}标题*',
            labelStyle: noteSmall,
            border: const OutlineInputBorder(
              borderSide: BorderSide(color: noteBorderColor),
              borderRadius: BorderRadius.all(Radius.circular(6)),
            ),
            focusedBorder: const OutlineInputBorder(
              borderSide: BorderSide(color: AppTheme.primary),
            ),
          ),
          maxLength: 12,
          maxLengthEnforcement: MaxLengthEnforcement.enforced,
        ),
        const SizedBox(height: 8),

        TextField(
          controller: task.descCtrl,
          style: noteText,
          decoration: InputDecoration(
            labelText: '任务${index + 1}描述（可选）',
            labelStyle: noteSmall,
            border: const OutlineInputBorder(
              borderSide: BorderSide(color: noteBorderColor),
              borderRadius: BorderRadius.all(Radius.circular(6)),
            ),
            focusedBorder: const OutlineInputBorder(
              borderSide: BorderSide(color: AppTheme.primary),
            ),
          ),
          maxLines: 2,
          maxLength: 40,
          maxLengthEnforcement: MaxLengthEnforcement.enforced,
        ),
        const SizedBox(height: 8),

        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            TextButton.icon(
              onPressed: onSelectImage,
              icon: const Icon(Icons.image, size: 16),
              label: Text('选择图片（可选）', style: noteSmall),
              style: TextButton.styleFrom(
                foregroundColor: AppTheme.primary,
                padding: EdgeInsets.zero,
              ),
            ),
            Spacer(),

            task.imagePath.isNotEmpty
                ? Expanded(
                    child: Container(
                      height: 140,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(6),
                        image: DecorationImage(
                          image: FileImage(File(task.imagePath)),
                          fit: BoxFit.contain,
                        ),
                        border: Border.all(color: noteBorderColor),
                      ),
                    ),
                  )
                : Text('未选择图片', style: noteSmall),
          ],
        ),

        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: onDelete,
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            child: Text(
              '删除任务${index + 1}',
              style: noteSmall.copyWith(color: AppTheme.errorVivid),
            ),
          ),
        ),
      ],
    ),
  );
}
