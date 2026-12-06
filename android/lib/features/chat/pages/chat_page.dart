// 对话页展示流式回复，处理一次性图库附件和生成反馈。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:torrid/core/modals/snack_bar.dart';
import 'package:torrid/features/chat/models/chat_models.dart';
import 'package:torrid/features/chat/providers/chat_providers.dart';
import 'package:torrid/features/chat/widgets/ai_feedback_widgets.dart';
import 'package:torrid/features/chat/widgets/chat_composer.dart';
import 'package:torrid/features/chat/widgets/chat_message_bubble.dart';
import 'package:torrid/features/chat/widgets/conversation_drawer.dart';

/// 使用设置中选定的本地 Ollama 模型，未选择时跟随服务端当前模型。
///
/// [args] 由"问问AI"入口传入：预置图片附件并直接进入输入态。
class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key, this.args});

  final ChatLaunchArgs? args;

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  // 「问问AI」附件在首次提交时清除，避免重建输入栏时再次预置。
  late List<ChatAttachment> _launchAttachments = [...?widget.args?.attachments];

  /// 是否自动贴住最新内容：用户向上翻阅历史时置为 false，回到底部再置回。
  bool _stickToBottom = true;

  static const double _bottomTolerance = 48;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottomIfSticking() {
    if (!_stickToBottom) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    });
  }

  void _jumpToBottom() {
    setState(() => _stickToBottom = true);
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      _scrollController.position.maxScrollExtent,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final position = notification.metrics;
    final atBottom =
        position.maxScrollExtent - position.pixels <= _bottomTolerance;
    if (atBottom != _stickToBottom) {
      setState(() => _stickToBottom = atBottom);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final loaded = ref.watch(chatControllerProvider);
    final state = loaded.value;
    if (state == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('对话')),
        body: Center(
          child: loaded.hasError
              ? TextButton(
                  onPressed: () => ref.invalidate(chatControllerProvider),
                  child: Text('对话加载失败，点击重试：${loaded.error}'),
                )
              : const CircularProgressIndicator(),
        ),
      );
    }
    final controller = ref.read(chatControllerProvider.notifier);
    final conversation = state.active;

    ref.listen(chatControllerProvider, (previous, next) {
      if (previous == next) return;
      _scrollToBottomIfSticking();
    });

    // 模型抢占等一次性通知用 SnackBar，失败留在输入栏上方供重试。
    ref.listen(chatControllerProvider.select((value) => value.value?.notice), (
      previous,
      next,
    ) {
      if (next == null || next == previous) return;
      showSnackBar(context, next, duration: const Duration(seconds: 3));
      controller.clearNotice();
    });

    return Scaffold(
      key: _scaffoldKey,
      appBar: AppBar(
        title: Text(
          conversation?.title ?? '对话',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 17),
        ),
        actions: [
          IconButton(
            tooltip: '近期回顾',
            onPressed: () => context.pushNamed('chat_review'),
            icon: const Icon(Icons.insights_outlined),
          ),
          IconButton(
            tooltip: '新对话',
            onPressed: () => controller.newConversation(),
            icon: const Icon(Icons.add_comment_outlined),
          ),
          IconButton(
            tooltip: '对话设置',
            onPressed: () => context.pushNamed('chat_settings'),
            icon: const Icon(Icons.tune),
          ),
        ],
      ),
      drawer: const ChatConversationDrawer(),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _onScroll,
                    child: _buildMessageList(state),
                  ),
                ),
                if (!_stickToBottom)
                  Positioned(
                    right: 12,
                    bottom: 12,
                    child: FloatingActionButton.small(
                      heroTag: 'chat_scroll_bottom',
                      tooltip: '回到最新',
                      onPressed: _jumpToBottom,
                      child: const Icon(Icons.arrow_downward_rounded, size: 18),
                    ),
                  ),
              ],
            ),
          ),
          if (state.error != null)
            AiErrorBar(error: state.error!, onRetry: controller.retry),
          ChatComposer(
            key: ValueKey(conversation?.id ?? 'empty'),
            streaming: state.streaming,
            initialAttachments: _launchAttachments,
            autoFocus: _launchAttachments.isNotEmpty,
            onSend: (text, attachments) {
              if (_launchAttachments.isNotEmpty) {
                setState(() => _launchAttachments = const []);
              }
              _stickToBottom = true;
              controller.send(text, attachments: attachments);
            },
            // 停止请求由控制器收尾，保留已收到的流式内容。
            onStop: controller.stop,
          ),
        ],
      ),
    );
  }

  Widget _buildMessageList(ChatState state) {
    final conversation = state.active;
    final messages = conversation?.messages ?? const <ChatMessage>[];

    if (messages.isEmpty) {
      return const AiCenteredNote(
        icon: Icons.auto_awesome,
        title: '本地 Qwen 对话',
        detail: '离线运行，可上传图片一起提问；对话记录只保存在本机。',
      );
    }

    final lastId = messages.last.id;
    return ListView.builder(
      controller: _scrollController,
      physics: const ClampingScrollPhysics(),
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: messages.length,
      itemBuilder: (context, index) {
        final message = messages[index];
        final isLast = index == messages.length - 1;
        return ChatMessageBubble(
          key: ValueKey(message.id),
          message: message,
          streaming:
              ref
                  .read(chatControllerProvider.notifier)
                  .isGenerating(conversation!.id) &&
              message.id == lastId &&
              !message.isUser,
          onRetry: isLast && (message.error != null || message.interrupted)
              ? () => ref.read(chatControllerProvider.notifier).retry()
              : null,
        );
      },
    );
  }
}
