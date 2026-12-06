// 对话与回顾共用的 NDJSON 流式事件解析。

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:torrid/core/services/network/api_client.dart';

/// 服务端在 NDJSON 流式事件里返回的错误（对话与回顾共用）。
class AiStreamException implements Exception {
  final String message;
  const AiStreamException(this.message);

  @override
  String toString() => message;
}

/// 一条流式事件。
class AiStreamEvent {
  /// 事件类型：`delta` / `thinking` / `done` / `error` / `stats` / `notice` / `aborted` / `ignore`（本地跳过非法行）。
  final String type;
  final String content;
  final String? error;

  const AiStreamEvent({required this.type, this.content = '', this.error});

  factory AiStreamEvent.fromJson(Map<String, dynamic> json) {
    return AiStreamEvent(
      type: (json['type'] ?? '').toString(),
      content: (json['content'] ?? '').toString(),
      error: json['error'] as String?,
    );
  }
}

/// 把服务端的 NDJSON 流（每行一个事件）解成事件流；`/chat` 与 `/review` 共用。
///
/// 逐行解析以保证跨分片的半行不会被误解析；非 200 时读取响应体里的 `error`
/// 作为提示（服务端未启用 AI 能力等情况都会走到这里）。
Stream<AiStreamEvent> streamNdjsonEvents(
  ApiClient client,
  String path,
  Map<String, dynamic> data, {
  CancelToken? cancelToken,
  required String failureLabel,
  Duration receiveTimeout = const Duration(minutes: 5),
}) async* {
  final response = await ApiClient.guard(
    () => client.postStream(
      path,
      data: data,
      cancelToken: cancelToken,
      receiveTimeout: receiveTimeout,
    ),
  );

  final stream = response.data?.stream;
  if (stream == null) {
    throw ApiException('服务端未返回$failureLabel内容');
  }

  if (response.statusCode != 200) {
    final text = await _readAll(stream);
    throw ApiException(
      _errorMessage(text, response.statusCode, failureLabel),
      statusCode: response.statusCode,
    );
  }

  yield* stream
      .cast<List<int>>()
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .where((line) => line.trim().isNotEmpty)
      .map(_decodeEvent);
}

AiStreamEvent _decodeEvent(String line) {
  try {
    final decoded = jsonDecode(line);
    if (decoded is Map<String, dynamic>) {
      return AiStreamEvent.fromJson(decoded);
    }
  } catch (_) {
    // 落单的非法行直接跳过，不让整轮生成失败
  }
  return const AiStreamEvent(type: 'ignore');
}

Future<String> _readAll(Stream<List<int>> stream) => stream
    .cast<List<int>>()
    .transform(const Utf8Decoder(allowMalformed: true))
    .join();

String _errorMessage(String body, int? statusCode, String failureLabel) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map && decoded['error'] != null) {
      return decoded['error'].toString();
    }
  } catch (_) {}
  final text = body.trim();
  if (text.isNotEmpty) return text;
  return '$failureLabel失败 (HTTP ${statusCode ?? '-'})';
}
