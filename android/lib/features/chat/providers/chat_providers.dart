// 对话状态管理与流式推理编排：维护多会话内存态、按上下文预算裁剪请求、控制取消令牌与附件生命周期。

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/core/services/io/io_service.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/features/chat/services/chat_store.dart';
import 'package:torrid/features/chat/models/chat_models.dart';
import 'package:torrid/features/chat/models/chat_options.dart';
import 'package:torrid/features/chat/services/ai_ndjson_stream.dart';
import 'package:torrid/features/chat/services/chat_api_service.dart';

part 'chat_providers.g.dart';

/// 对话设置（本地持久化）。
@Riverpod(keepAlive: true)
class ChatOptionsController extends _$ChatOptionsController {
  @override
  ChatOptions build() => loadChatOptions();

  /// 保存本机设置并更新后续请求使用的选项。
  Future<void> update(ChatOptions options) async {
    state = options;
    await saveChatOptions(options);
  }
}

/// 会话列表与当前会话状态。
class ChatState {
  final List<ChatConversation> conversations;

  /// 当前会话 ID；为空表示还没有任何会话。
  final String? activeId;

  /// 正在等待/接收模型回复。
  final bool streaming;

  /// 本轮失败提示（展示在输入框上方，可重试）。
  final String? error;

  /// 一次性提示（如模型被抢占、切换），展示后由页面清除。
  final String? notice;

  const ChatState({
    this.conversations = const [],
    this.activeId,
    this.streaming = false,
    this.error,
    this.notice,
  });

  ChatConversation? get active {
    for (final item in conversations) {
      if (item.id == activeId) return item;
    }
    return conversations.isEmpty ? null : conversations.first;
  }

  ChatState copyWith({
    List<ChatConversation>? conversations,
    String? activeId,
    bool? streaming,
    String? error,
    String? notice,
    bool clearError = false,
    bool clearNotice = false,
  }) {
    return ChatState(
      conversations: conversations ?? this.conversations,
      activeId: activeId ?? this.activeId,
      streaming: streaming ?? this.streaming,
      error: clearError ? null : (error ?? this.error),
      notice: clearNotice ? null : (notice ?? this.notice),
    );
  }
}

/// 聊天控制器：编排本地会话持久化、上下文裁剪、附件编码与 NDJSON 流式推理。
///
/// 持久化与并发不变量：
/// - 发起本轮前即写入用户消息与占位助手消息，流式增量仅更新内存，本轮结束/取消/异常后在 `finally` 统一落库；
/// - 每次请求生成独立 [CancelToken]，所有异步回写以 `identical(_cancelToken, cancelToken)` 护卫，
///   避免被删除或中断的旧流覆写新状态；
/// - 画廊图片只下发 `media_ids` 由后端就地读取，本地图片在后台 Isolate 转 base64，删会话时同步删除本地图片文件。
@Riverpod(keepAlive: true)
class ChatController extends _$ChatController {
  CancelToken? _cancelToken;
  String? _runningConversationId;

  ChatState get _chat => state.requireValue;
  set _chat(ChatState value) => state = AsyncData(value);

  ChatStore get _store => ref.read(chatStoreProvider);

  @override
  Future<ChatState> build() async {
    ref.onDispose(() => _cancelToken?.cancel());
    final conversations = await _store.conversations();
    return ChatState(
      conversations: conversations,
      activeId: conversations.firstOrNull?.id,
    );
  }

  /// 新建会话并切换过去（顺手清掉此前没说过话的空会话，避免列表越积越多）。
  Future<void> newConversation() async {
    final empties = [
      for (final item in _chat.conversations)
        if (item.isEmpty) item.id,
    ];
    final conversation = ChatConversation.empty();
    await _store.newConversation(conversation, empties);
    _chat = _chat.copyWith(
      conversations: _sorted([
        for (final item in _chat.conversations)
          if (!empties.contains(item.id)) item,
        conversation,
      ]),
      activeId: conversation.id,
      clearError: true,
    );
  }

  /// 切换会话。
  Future<void> select(String id) async {
    if (id == _chat.activeId) return;
    _chat = _chat.copyWith(activeId: id, clearError: true);
  }

  /// 删除会话并清理本地附件文件。若会话仍在生成，先取消并使其请求令牌失效。
  Future<void> deleteConversation(String id) async {
    if (_runningConversationId == id) {
      _cancelToken?.cancel();
      _cancelToken = null;
      _runningConversationId = null;
      _chat = _chat.copyWith(streaming: false);
    }
    final target = _conversationById(id);
    await _store.deleteConversation(id);
    await _deleteAttachmentFiles(target);

    final remaining = _sorted(
      [..._chat.conversations]..removeWhere((item) => item.id == id),
    );
    _chat = _chat.copyWith(
      conversations: remaining,
      activeId: _chat.activeId == id && remaining.isNotEmpty
          ? remaining.first.id
          : _chat.activeId,
      clearError: true,
    );
  }

  /// 清空全部会话（连同本地图片）。
  Future<void> clearAll() async {
    _cancelToken?.cancel();
    _cancelToken = null;
    _runningConversationId = null;
    await _store.clearConversations();
    for (final conversation in _chat.conversations) {
      await _deleteAttachmentFiles(conversation);
    }
    _chat = const ChatState();
  }

  /// 发送一轮消息（[attachments] 为本轮附带图片）。
  Future<void> send(
    String text, {
    List<ChatAttachment> attachments = const [],
  }) async {
    if (_chat.streaming) return;
    final prompt = text.trim();
    if (prompt.isEmpty && attachments.isEmpty) return;

    final conversation = _chat.active ?? ChatConversation.empty();

    final userMessage = ChatMessage.user(
      content: prompt,
      attachments: attachments,
    );
    final assistantMessage = ChatMessage.assistant();
    final title = conversation.title == '新对话' && prompt.isNotEmpty
        ? _titleOf(prompt)
        : conversation.title;

    final updated = conversation.copyWith(
      title: title,
      messages: [...conversation.messages, userMessage, assistantMessage],
      updatedAt: DateTime.now(),
    );
    if (await _beginTurn(updated)) {
      await _runTurn(conversation.id, assistantMessage.id);
    }
  }

  /// 重试：剔除结尾失败的回复后重新请求。
  Future<void> retry() async {
    final conversation = _chat.active;
    if (conversation == null || _chat.streaming) return;

    final history = [...conversation.messages];
    while (history.isNotEmpty && !history.last.isUser) {
      history.removeLast();
    }
    if (history.isEmpty) return;

    final assistantMessage = ChatMessage.assistant();
    final updated = conversation.copyWith(
      messages: [...history, assistantMessage],
      updatedAt: DateTime.now(),
    );
    if (await _beginTurn(updated)) {
      await _runTurn(conversation.id, assistantMessage.id);
    }
  }

  /// 中断当前回复，由流的收尾逻辑保存已收到的内容和中断状态。
  void stop() {
    _cancelToken?.cancel();
  }

  /// 清除一次性提示（页面展示后调用）。
  void clearNotice() => _chat = _chat.copyWith(clearNotice: true);

  /// 判断指定会话当前是否正处于流式生成中。
  bool isGenerating(String id) =>
      _chat.streaming && _runningConversationId == id;

  /// 执行一轮流式推理并在终态落库，通过 token 身份比对隔离并发取消或删会话。
  Future<void> _runTurn(
    String conversationId,
    String assistantMessageId,
  ) async {
    if (_runningConversationId != conversationId ||
        _conversationById(conversationId) == null) {
      return;
    }
    final options = ref.read(chatOptionsControllerProvider);
    final cancelToken = CancelToken();
    _cancelToken = cancelToken;

    try {
      final messages = await _buildRequestMessages(
        _conversationById(conversationId)?.messages ?? const [],
      );
      if (cancelToken.isCancelled) throw cancelToken.cancelError!;
      final stream = ref
          .read(chatApiProvider)
          .chat(messages: messages, options: options, cancelToken: cancelToken);

      await for (final event in stream) {
        if (!identical(_cancelToken, cancelToken)) return;
        if (cancelToken.isCancelled) throw cancelToken.cancelError!;
        switch (event.type) {
          case 'thinking':
            _patchAssistant(
              conversationId,
              assistantMessageId,
              thinking: event.content,
            );
          case 'delta':
            _patchAssistant(
              conversationId,
              assistantMessageId,
              content: event.content,
            );
          case 'notice':
            // 服务端告知"抢占了谁"，属于提示而非错误
            _chat = _chat.copyWith(notice: event.content);
          case 'aborted':
            // 被另一个模型抢占：标为可重试的中断，不计入上下文
            _patchAssistant(
              conversationId,
              assistantMessageId,
              interrupted: true,
            );
            _chat = _chat.copyWith(notice: event.error);
            return;
          case 'error':
            throw AiStreamException(event.error ?? '模型返回错误');
          default:
            break;
        }
      }
      if (cancelToken.isCancelled) throw cancelToken.cancelError!;
      if (identical(_cancelToken, cancelToken)) {
        _finishAssistant(conversationId, assistantMessageId);
      }
    } catch (e) {
      if (!identical(_cancelToken, cancelToken)) return;
      final cancelled = ApiClient.isCancelError(e);
      _patchAssistant(
        conversationId,
        assistantMessageId,
        error: cancelled ? null : e.toString(),
        interrupted: cancelled,
      );
      _chat = _chat.copyWith(
        error: cancelled ? null : e.toString(),
        clearError: cancelled,
      );
    } finally {
      if (identical(_cancelToken, cancelToken)) {
        try {
          // 正常完成、抢占、主动取消和失败共用一次终态落库，之后才解除生成状态。
          await _persistConversation(conversationId);
        } catch (error) {
          if (identical(_cancelToken, cancelToken)) {
            _chat = _chat.copyWith(error: '对话保存失败：$error');
          }
        } finally {
          if (identical(_cancelToken, cancelToken)) {
            _cancelToken = null;
            _runningConversationId = null;
            _chat = _chat.copyWith(streaming: false);
          }
        }
      }
    }
  }

  /// 组装请求消息：只带可用消息，且仅最近两条带图消息重复发送图片。
  ///
  /// 更早的图片对上下文已无价值，却会持续占用上下文窗口与上行带宽。
  Future<List<Map<String, dynamic>>> _buildRequestMessages(
    List<ChatMessage> messages,
  ) async {
    final usable = chatContext(
      messages,
      numCtx: ref.read(chatOptionsControllerProvider).numCtx,
    );
    final keepFrom = _imageKeepIndex(usable);

    final payloads = <Map<String, dynamic>>[];
    for (var i = 0; i < usable.length; i++) {
      final message = usable[i];
      if (message.content.runes.length > 32000) {
        throw const FormatException('单条消息最多支持 32000 字，请缩短后发送');
      }
      final attachments = i >= keepFrom
          ? await _attachmentPayload(message.attachments)
          : <String, List<String>>{};
      if (message.content.trim().isEmpty && attachments.isEmpty) continue;
      payloads.add({
        'role': message.role,
        'content': message.content,
        ...attachments,
      });
    }
    return payloads;
  }

  int _imageKeepIndex(List<ChatMessage> messages) {
    var kept = 0;
    for (var i = messages.length - 1; i >= 0; i--) {
      if (messages[i].attachments.isEmpty) continue;
      kept++;
      if (kept == 2) return i;
    }
    return 0;
  }

  // 画廊附件只传 media_ids 供服务端读取，本地附件编码后内联。
  Future<Map<String, List<String>>> _attachmentPayload(
    List<ChatAttachment> items,
  ) async {
    final mediaIds = <String>[];
    final images = <String>[];
    for (final item in items) {
      if (item.isMedia) {
        mediaIds.add(item.mediaId!);
      } else if (item.isLocal) {
        final base64 = await readLocalImage(item.imagePath!);
        if (base64 == null) throw const FormatException('图片无法读取，请重新添加');
        images.add(base64);
      }
    }
    return {
      if (mediaIds.isNotEmpty) 'media_ids': mediaIds,
      if (images.isNotEmpty) 'images': images,
    };
  }

  Future<void> _deleteAttachmentFiles(ChatConversation? conversation) async {
    if (conversation == null) return;
    for (final message in conversation.messages) {
      for (final attachment in message.attachments) {
        if (!attachment.isLocal) continue;
        try {
          final file = await IoService.getImageFile(attachment.imagePath!);
          if (file != null) await file.delete();
        } catch (_) {
          // 文件已不存在等异常无需打断删除流程
        }
      }
    }
  }

  /// 更新指定会话里某条助手消息（增量拼接思考链与回答）。
  void _patchAssistant(
    String conversationId,
    String messageId, {
    String? content,
    String? thinking,
    String? error,
    bool? interrupted,
  }) {
    final conversation = _conversationById(conversationId);
    if (conversation == null) return;

    final messages = [
      for (final message in conversation.messages)
        if (message.id == messageId && !message.isUser)
          message.copyWith(
            content: '${message.content}${content ?? ''}',
            thinking: '${message.thinking}${thinking ?? ''}',
            error: error,
            interrupted: interrupted,
            clearError: error == null,
          )
        else
          message,
    ];
    _chat = _chat.copyWith(
      conversations: _replaceConversation(
        conversation.copyWith(messages: messages, updatedAt: DateTime.now()),
        resort: false,
      ),
    );
  }

  /// 一轮结束：模型什么都没返回时标记为失败。
  void _finishAssistant(String conversationId, String messageId) {
    final conversation = _conversationById(conversationId);
    if (conversation == null) return;
    final messages = [
      for (final message in conversation.messages)
        if (message.id == messageId &&
            !message.isUser &&
            message.content.trim().isEmpty)
          message.copyWith(error: '模型没有返回内容')
        else
          message,
    ];
    _chat = _chat.copyWith(
      conversations: _replaceConversation(
        conversation.copyWith(messages: messages, updatedAt: DateTime.now()),
      ),
    );
  }

  ChatConversation? _conversationById(String id) {
    for (final conversation in _chat.conversations) {
      if (conversation.id == id) return conversation;
    }
    return null;
  }

  List<ChatConversation> _replaceConversation(
    ChatConversation conversation, {
    bool resort = true,
  }) {
    if (!resort) {
      final list = List<ChatConversation>.of(_chat.conversations);
      final index = list.indexWhere((item) => item.id == conversation.id);
      if (index >= 0) {
        list[index] = conversation;
        return list;
      }
    }
    return _sorted([
      for (final item in _chat.conversations)
        if (item.id != conversation.id) item,
      conversation,
    ]);
  }

  Future<bool> _beginTurn(ChatConversation conversation) async {
    _runningConversationId = conversation.id;
    _chat = _chat.copyWith(
      conversations: _replaceConversation(conversation),
      activeId: conversation.id,
      streaming: true,
      clearError: true,
    );
    try {
      await _store.save(conversation);
      return true;
    } catch (error) {
      if (_runningConversationId == conversation.id) {
        _runningConversationId = null;
        _chat = _chat.copyWith(streaming: false, error: '对话保存失败：$error');
      }
      return false;
    }
  }

  Future<void> _persistConversation(String id) async {
    final conversation = _conversationById(id);
    if (conversation == null || conversation.isEmpty) return;
    await _store.save(conversation);
  }

  List<ChatConversation> _sorted(List<ChatConversation> items) {
    items.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return items;
  }

  String _titleOf(String prompt) {
    final single = prompt.replaceAll(RegExp(r'\s+'), ' ').trim();
    return single.length <= 18 ? single : '${single.substring(0, 18)}…';
  }
}

/// 读取本地图片为 base64（供内联发送，在后台 Isolate 编码避免阻塞主线程）。
Future<String?> readLocalImage(String relativePath) async {
  try {
    final file = await IoService.getImageFile(relativePath);
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    return Isolate.run(() => base64Encode(bytes));
  } catch (_) {
    return null;
  }
}
