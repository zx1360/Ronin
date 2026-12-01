import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/modals/confirm_modal.dart';
import 'package:torrid/core/modals/snack_bar.dart';
import 'package:torrid/core/modals/text_input_dialog.dart';
import 'package:torrid/features/gallery/models/tag.dart';
import 'package:torrid/features/gallery/providers/gallery_providers.dart';

/// 标签树常用操作（Gallery 标签管理与 Album 标签抽屉共用）。
///
/// [localFirst] 为 true 时走离线队列（Gallery）；false 时直达服务端（Album）。
Future<bool> promptCreateTag(
  BuildContext context,
  WidgetRef ref, {
  String? parentId,
  required bool localFirst,
}) async {
  final name = await showTextInputDialog(
    context,
    title: parentId == null ? '新建根标签' : '新建子标签',
    label: '标签名称',
    confirmText: '创建',
  );
  if (!context.mounted || name == null || name.isEmpty) return false;
  try {
    await ref
        .read(tagTreeProvider.notifier)
        .createTag(name: name, parentId: parentId, localFirst: localFirst);
    return true;
  } catch (e) {
    if (context.mounted) displaySnackBar(context, '创建失败: $e');
    return false;
  }
}

Future<void> promptRenameTag(
  BuildContext context,
  WidgetRef ref,
  Tag tag, {
  required bool localFirst,
}) async {
  final name = await showTextInputDialog(
    context,
    title: '重命名标签',
    initial: tag.name,
    label: '标签名称',
  );
  if (!context.mounted || name == null || name.isEmpty || name == tag.name) {
    return;
  }
  try {
    await ref
        .read(tagTreeProvider.notifier)
        .renameTag(tag, name, localFirst: localFirst);
  } catch (e) {
    if (context.mounted) displaySnackBar(context, '重命名失败: $e');
  }
}

Future<bool> confirmDeleteTag(
  BuildContext context,
  WidgetRef ref,
  Tag tag, {
  required bool localFirst,
}) async {
  final confirmed = await showConfirmDialog(
    context: context,
    title: '删除标签',
    content: '确定删除标签 "${tag.name}" 吗？\n其子标签与媒体关联将一并删除。',
    confirmText: '删除',
    danger: true,
  );
  if (!confirmed || !context.mounted) return false;
  try {
    await ref
        .read(tagTreeProvider.notifier)
        .deleteTag(tag.id, localFirst: localFirst);
    return true;
  } catch (e) {
    if (context.mounted) displaySnackBar(context, '删除失败: $e');
    return false;
  }
}

Future<void> toggleFavoriteTag(
  BuildContext context,
  WidgetRef ref,
  Tag tag,
  bool value, {
  required bool localFirst,
}) async {
  try {
    await ref
        .read(tagTreeProvider.notifier)
        .setFavorite(tag.id, value, localFirst: localFirst);
  } catch (e) {
    if (context.mounted) displaySnackBar(context, '快捷标签更新失败: $e');
  }
}

Future<bool> moveTagWithToast(
  BuildContext context,
  WidgetRef ref,
  String tagId,
  String? newParentId, {
  required bool localFirst,
}) async {
  try {
    await ref
        .read(tagTreeProvider.notifier)
        .moveTag(tagId, newParentId, localFirst: localFirst);
    return true;
  } catch (e) {
    if (context.mounted) displaySnackBar(context, '移动失败: $e');
    return false;
  }
}
