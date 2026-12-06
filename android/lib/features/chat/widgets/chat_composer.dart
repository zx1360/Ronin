// 对话底部输入栏：支持多行输入、选图压缩入本地目录、附件预览及页面退出时清理未发送图片。

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:torrid/app/theme/theme_book.dart';
import 'package:torrid/core/modals/snack_bar.dart';
import 'package:torrid/core/services/debug/logging_service.dart';
import 'package:torrid/core/services/io/io_service.dart';
import 'package:torrid/features/chat/models/chat_models.dart';
import 'package:torrid/features/chat/widgets/chat_attachment_thumb.dart';

/// 管理发送前的图片草稿，并按生成状态切换发送与停止按钮。
class ChatComposer extends StatefulWidget {
  const ChatComposer({
    super.key,
    required this.streaming,
    required this.onSend,
    required this.onStop,
    this.initialAttachments = const [],
    this.autoFocus = false,
  });

  final bool streaming;
  final void Function(String text, List<ChatAttachment> attachments) onSend;
  final VoidCallback onStop;

  /// 进入页面时预置的附件（"问问AI"带过来的图片）。
  final List<ChatAttachment> initialAttachments;
  final bool autoFocus;

  @override
  State<ChatComposer> createState() => _ChatComposerState();
}

class _ChatComposerState extends State<ChatComposer> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final List<ChatAttachment> _attachments = [];
  final _unsentImages = <String>{};
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    _attachments.addAll(widget.initialAttachments);
    if (widget.autoFocus) {
      // 进入即处于键入态：等首帧布局完成再请求焦点，否则软键盘不会弹出
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    for (final key in _unsentImages) {
      unawaited(_deleteUnsentImage(key));
    }
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  // 每次只选一张并串行导入，可重复添加。服务端限制单张内联图和请求体大小。
  Future<void> _pickImage() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        // 选图时限制宽度并压缩，减小后续内联上传体积。
        maxWidth: 1280,
        imageQuality: 85,
      );
      if (picked == null) return;

      final relativePath = await IoService.importUserImage(
        'img_storage/chat',
        File(picked.path),
      );
      if (!mounted) {
        await IoService.deleteUserFile(relativePath);
        return;
      }
      setState(() {
        _unsentImages.add(relativePath);
        _attachments.add(
          ChatAttachment.local(relativePath, fileName: picked.name),
        );
      });
    } catch (e) {
      if (mounted) showSnackBar(context, '选择图片失败: $e');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _submit() {
    if (widget.streaming) return;
    final text = _controller.text;
    if (text.trim().isEmpty && _attachments.isEmpty) return;
    widget.onSend(text, List.of(_attachments));
    // 提交后由会话管理图片文件，输入栏只清理还未提交的图片。
    _unsentImages.clear();
    _controller.clear();
    setState(() => _attachments.clear());
  }

  Future<void> _deleteUnsentImage(String key) async {
    try {
      await IoService.deleteUserFile(key);
    } catch (error) {
      AppLogger().warning('清理未发送的对话图片失败: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final canSend =
        _controller.text.trim().isNotEmpty || _attachments.isNotEmpty;

    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surfaceContainer,
        border: Border(top: BorderSide(color: AppTheme.outline.withAlpha(120))),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_attachments.isNotEmpty) _buildAttachmentPreview(),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    onPressed: _picking || widget.streaming ? null : _pickImage,
                    icon: const Icon(Icons.image_outlined),
                    color: AppTheme.primary,
                    tooltip: '上传图片',
                  ),
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      focusNode: _focusNode,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.newline,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: '说点什么…',
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _buildActionButton(canSend),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // 生成中按钮用于停止，空闲时有非空正文或附件才可发送。
  Widget _buildActionButton(bool canSend) {
    if (widget.streaming) {
      return IconButton.filled(
        onPressed: widget.onStop,
        icon: const Icon(Icons.stop_rounded),
        tooltip: '停止生成',
      );
    }
    return IconButton.filled(
      onPressed: canSend ? _submit : null,
      icon: const Icon(Icons.arrow_upward_rounded),
      tooltip: '发送',
    );
  }

  Widget _buildAttachmentPreview() {
    return SizedBox(
      height: 76,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        itemCount: _attachments.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final item = _attachments[index];
          return Stack(
            clipBehavior: Clip.none,
            children: [
              ChatAttachmentThumb(attachment: item, composerPreview: true),
              Positioned(
                right: -6,
                top: -6,
                child: GestureDetector(
                  onTap: () {
                    final key = item.imagePath;
                    setState(() => _attachments.removeAt(index));
                    if (key != null && _unsentImages.remove(key)) {
                      unawaited(_deleteUnsentImage(key));
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.all(2),
                    decoration: const BoxDecoration(
                      color: AppTheme.onSurface,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.close,
                      size: 13,
                      color: AppTheme.surface,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
