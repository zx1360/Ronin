// 座右铭设置页：管理侧边栏随机展示的座右铭列表，支持新增、编辑与删除（至少保留一条）。

import 'package:torrid/core/modals/confirm_modal.dart';
import 'package:torrid/core/modals/snack_bar.dart';
import 'package:torrid/core/modals/text_input_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:torrid/app/theme/theme_book.dart';
import 'package:torrid/core/constants/spacing.dart';
import 'package:torrid/providers/personalization/personalization_providers.dart';

/// 侧边栏座右铭列表管理页面，所有变更经 `appSettingsProvider` 持久化。
class MottoSettingPage extends ConsumerStatefulWidget {
  const MottoSettingPage({super.key});

  @override
  ConsumerState<MottoSettingPage> createState() => _MottoSettingPageState();
}

class _MottoSettingPageState extends ConsumerState<MottoSettingPage> {
  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);
    final mottos = settings.mottos;

    return Scaffold(
      appBar: AppBar(
        title: const Text('座右铭设置'),
        actions: [
          IconButton(
            onPressed: _showAddDialog,
            icon: const Icon(Icons.add),
            tooltip: '添加座右铭',
          ),
        ],
      ),
      body: mottos.isEmpty ? _buildEmptyState() : _buildMottoList(mottos),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.format_quote_outlined, size: 80, color: AppTheme.outline),
          const SizedBox(height: AppSpacing.md),
          Text(
            '暂无座右铭',
            style: TextStyle(fontSize: 16, color: AppTheme.onSurfaceVariant),
          ),
          const SizedBox(height: AppSpacing.lg),
          OutlinedButton.icon(
            onPressed: _showAddDialog,
            icon: const Icon(Icons.add),
            label: const Text('添加座右铭'),
          ),
        ],
      ),
    );
  }

  Widget _buildMottoList(List<String> mottos) {
    return ListView.builder(
      padding: const EdgeInsets.all(AppSpacing.md),
      itemCount: mottos.length,
      itemBuilder: (context, index) {
        return _buildMottoCard(mottos[index], index, mottos.length);
      },
    );
  }

  Widget _buildMottoCard(String motto, int index, int total) {
    final isOnlyOne = total == 1;

    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: InkWell(
        onTap: () => _showEditDialog(index, motto),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.format_quote, color: AppTheme.primary, size: 24),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      motto,
                      style: const TextStyle(fontSize: 16, height: 1.5),
                    ),
                    if (total > 1) ...[
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        '${index + 1} / $total',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              PopupMenuButton<String>(
                onSelected: (value) {
                  if (value == 'edit') {
                    _showEditDialog(index, motto);
                  } else if (value == 'delete') {
                    _confirmDelete(index, isOnlyOne);
                  }
                },
                itemBuilder: (context) => [
                  const PopupMenuItem(
                    value: 'edit',
                    child: Row(
                      children: [
                        Icon(Icons.edit_outlined, size: 20),
                        SizedBox(width: 8),
                        Text('编辑'),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    enabled: !isOnlyOne,
                    child: Row(
                      children: [
                        Icon(
                          Icons.delete_outline,
                          size: 20,
                          color: isOnlyOne ? Colors.grey : Colors.red,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '删除',
                          style: TextStyle(
                            color: isOnlyOne ? Colors.grey : Colors.red,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showAddDialog() async {
    final savedResult = await showTextInputDialog(
      context,
      title: '添加座右铭',
      initial: '',
      hint: '输入你的座右铭...',
      maxLength: 100,
      maxLines: 3,
      allowEmpty: false,
      confirmText: '添加',
    );
    if (!mounted) return;

    if (savedResult != null && savedResult.isNotEmpty) {
      await ref.read(appSettingsProvider.notifier).addMotto(savedResult);
    }
  }

  Future<void> _showEditDialog(int index, String currentMotto) async {
    final savedResult = await showTextInputDialog(
      context,
      title: '编辑座右铭',
      initial: currentMotto,
      hint: '输入你的座右铭...',
      maxLength: 100,
      maxLines: 3,
      allowEmpty: false,
      confirmText: '保存',
    );
    if (!mounted) return;

    if (savedResult != null &&
        savedResult.isNotEmpty &&
        savedResult != currentMotto) {
      await ref
          .read(appSettingsProvider.notifier)
          .updateMotto(index, savedResult);
    }
  }

  Future<void> _confirmDelete(int index, bool isOnlyOne) async {
    if (isOnlyOne) {
      displaySnackBar(context, '至少需要保留一条座右铭');
      return;
    }

    final confirmed = await showConfirmDialog(
      context: context,
      title: '确认删除',
      content: '确定要删除这条座右铭吗？',
      confirmText: '删除',
      danger: true,
    );

    if (confirmed && mounted) {
      await ref.read(appSettingsProvider.notifier).removeMotto(index);
    }
  }
}
