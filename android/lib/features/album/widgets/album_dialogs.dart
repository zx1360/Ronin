// 相册通用弹窗：按年月跳转选择器与软删除二次确认对话框。

import 'package:flutter/material.dart';
import 'package:torrid/core/modals/confirm_modal.dart';

/// 打开年月选择对话框，返回所选月份的首日 `DateTime(year, month)`。
Future<DateTime?> showAlbumMonthPicker(
  BuildContext context,
  DateTime initial,
) => showDialog<DateTime>(
  context: context,
  builder: (_) => _MonthPickerDialog(initial: initial),
);

class _MonthPickerDialog extends StatefulWidget {
  final DateTime initial;

  const _MonthPickerDialog({required this.initial});

  @override
  State<_MonthPickerDialog> createState() => _MonthPickerDialogState();
}

class _MonthPickerDialogState extends State<_MonthPickerDialog> {
  late int _year = widget.initial.year.clamp(1, 9998);
  late final int _lastYear = DateTime.now().year.clamp(_year, 9998);
  bool _pickingYear = false;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('跳到月份'),
      content: SizedBox(
        width: 300,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            OutlinedButton.icon(
              onPressed: () => setState(() => _pickingYear = !_pickingYear),
              icon: Icon(_pickingYear ? Icons.expand_less : Icons.expand_more),
              label: Text('$_year年'),
            ),
            SizedBox(
              height: 180,
              child: _pickingYear
                  ? YearPicker(
                      firstDate: DateTime(1),
                      lastDate: DateTime(_lastYear, 12, 31),
                      selectedDate: DateTime(_year),
                      onChanged: (date) => setState(() {
                        _year = date.year;
                        _pickingYear = false;
                      }),
                    )
                  : GridView.count(
                      crossAxisCount: 4,
                      mainAxisExtent: 52,
                      physics: const NeverScrollableScrollPhysics(),
                      children: [
                        for (var month = 1; month <= 12; month++)
                          TextButton(
                            onPressed: () =>
                                Navigator.pop(context, DateTime(_year, month)),
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                            ),
                            child: Text('$month月'),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ],
    );
  }
}

/// 确认将 [count] 项媒体标记为待删除；[onlySelected] 为 false 时提示会连带捆绑成员。
Future<bool> confirmAlbumDeletion(
  BuildContext context,
  int count, {
  bool onlySelected = false,
}) => showConfirmDialog(
  context: context,
  title: '标记待删除',
  content:
      '将选中的 $count 项标记为待删除。'
      '${onlySelected ? '' : '捆绑成员会随主文件一同标记。'}'
      '在桌面端执行处理前，可开启「含待删除」恢复。',
  confirmText: '标记待删除',
  danger: true,
);
