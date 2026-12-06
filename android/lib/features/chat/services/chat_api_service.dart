// 服务端对话 API：模型探测、预热加载与流式推理。

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/features/chat/models/chat_options.dart';
import 'package:torrid/features/chat/services/ai_ndjson_stream.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

/// 服务端对话接口（`POST /API/ai/chat`，NDJSON 流）。
final chatApiProvider = Provider<ChatApiService>((ref) {
  return ChatApiService(ref.watch(apiClientManagerProvider));
});

/// 一个可选的对话模型（由服务端下发，实时来自本机 Ollama 的已安装模型）。
class ChatModelOption {
  final String model;

  /// 本机是否已安装（由服务端判定，端上不自行比较名称）。
  final bool installed;

  /// 是否带视觉能力：不带的话发图片提问会答非所问。
  final bool vision;

  /// 服务端当前选定的模型。
  final bool current;

  const ChatModelOption({
    required this.model,
    required this.installed,
    required this.vision,
    required this.current,
  });
}

/// 服务端对话默认值与模型候选。
class ChatServerInfo {
  /// 当前选定的标注模型（即不逐次指定 model 时使用的那个）。
  final String model;

  /// 当前正在推理的模型（空 = 空闲）。
  final String activeModel;

  /// 可选的对话模型候选（服务端拿不到本机模型时为空）。
  final List<ChatModelOption> candidates;

  final int numCtx;
  final int keepAliveSeconds;
  final bool ready;

  const ChatServerInfo({
    required this.model,
    required this.activeModel,
    required this.candidates,
    required this.numCtx,
    required this.keepAliveSeconds,
    required this.ready,
  });

  factory ChatServerInfo.fromJson(Map<String, dynamic> data) => ChatServerInfo(
    model: data['model'] as String,
    activeModel: data['active_model'] as String,
    candidates: [
      for (final item in (data['candidates'] as List? ?? const []))
        ChatModelOption(
          model: item['model'] as String,
          installed: item['installed'] as bool,
          vision: item['vision'] as bool,
          current: item['is_current'] as bool,
        ),
    ],
    numCtx: data['num_ctx'] as int,
    keepAliveSeconds: data['keep_alive_seconds'] as int,
    ready: data['ready'] as bool,
  );
}

/// 封装 `/API/ai/chat*` 的模型探测、预热加载与流式推理接口。
class ChatApiService {
  ChatApiService(this._client);

  final ApiClient _client;

  /// 拉取服务端默认推理参数与实时 Ollama 模型候选列表。
  Future<ChatServerInfo> info({CancelToken? cancelToken}) =>
      ApiClient.guard(() async {
        final response = await _client.get(
          '/API/ai/chat/info',
          queryParams: {'refresh': 'true'},
          cancelToken: cancelToken,
        );
        return ChatServerInfo.fromJson(response.data as Map<String, dynamic>);
      });

  /// 启动或预热指定模型（冷启动加载大模型耗时较长，接收超时放宽至 125 秒）。
  Future<ChatServerInfo> startModel(
    ChatOptions options,
    String model, {
    CancelToken? cancelToken,
  }) => ApiClient.guard(() async {
    final response = await _client.postJson(
      '/API/ai/chat/start',
      data: {
        'model': model,
        'num_ctx': options.numCtx,
        if (options.customKeepAlive)
          'keep_alive_seconds': options.keepAliveSeconds,
      },
      receiveTimeout: const Duration(seconds: 125),
      cancelToken: cancelToken,
    );
    return ChatServerInfo.fromJson(response.data as Map<String, dynamic>);
  });

  /// 发起一次流式对话。
  Stream<AiStreamEvent> chat({
    required List<Map<String, dynamic>> messages,
    required ChatOptions options,
    CancelToken? cancelToken,
    bool json = false,
  }) {
    return streamNdjsonEvents(
      _client,
      '/API/ai/chat',
      {
        'messages': messages,
        if (json) 'json': true,
        ...options.toRequestFields(),
      },
      cancelToken: cancelToken,
      failureLabel: '对话请求',
    );
  }
}
