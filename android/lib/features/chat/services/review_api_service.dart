// 服务端近期回顾 API（`/API/ai/review*`）：含随笔 schema 校验、NDJSON 回顾流与预设读写。

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/features/chat/models/review_models.dart';
import 'package:torrid/features/chat/services/chat_api_service.dart';
import 'package:torrid/features/essay/services/essay_contract.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

/// 服务端回顾接口（`/API/ai/review*`）。
final reviewApiProvider = Provider<ReviewApiService>((ref) {
  return ReviewApiService(ref.watch(apiClientManagerProvider));
});

/// 封装近期回顾流式生成与服务端权威预设的读写接口。
class ReviewApiService {
  ReviewApiService(this._client);

  final ApiClient _client;

  /// 生成一次回顾：先校验随笔 schema 版本兼容性，再订阅 NDJSON 流（首事件通常为 `stats` 统计）。
  Stream<ChatStreamEvent> generate({
    required Map<String, dynamic> request,
    CancelToken? cancelToken,
  }) async* {
    await ApiClient.guard(() async {
      final response = await _client.postJson(
        '/API/user-data/check-images/essay',
        data: {
          'filenames': <String>[],
          'essay_schema_version': essaySchemaVersion,
        },
        cancelToken: cancelToken,
      );
      requireEssaySchema(response.data);
    });
    yield* streamNdjsonEvents(
      _client,
      '/API/ai/review',
      request,
      cancelToken: cancelToken,
      failureLabel: '回顾请求',
    );
  }

  /// 读取服务端预设（权威副本）。
  Future<List<ReviewPreset>> fetchPresets({CancelToken? cancelToken}) =>
      ApiClient.guard(() async {
        final response = await _client.get(
          '/API/ai/review/presets',
          cancelToken: cancelToken,
        );
        return _parsePresets(response.data);
      });

  /// 整体替换服务端预设，返回服务端规整后的列表。
  Future<List<ReviewPreset>> savePresets(List<ReviewPreset> presets) =>
      ApiClient.guard(() async {
        final response = await _client.putJson(
          '/API/ai/review/presets',
          data: {
            'presets': [for (final preset in presets) preset.toJson()],
          },
        );
        return _parsePresets(response.data);
      });

  List<ReviewPreset> _parsePresets(dynamic data) {
    if (data is! Map || data['presets'] is! List) {
      throw const FormatException('服务端返回了无效的回顾预设');
    }
    final presets = (data['presets'] as List)
        .map(
          (item) =>
              ReviewPreset.fromJson(Map<String, dynamic>.from(item as Map)),
        )
        .toList();
    final ids = <String>{};
    if (presets.any(
      (preset) =>
          preset.id.isEmpty || !ids.add(preset.id) || preset.problem != null,
    )) {
      throw const FormatException('回顾预设缺少必要字段或 ID 重复');
    }
    return presets;
  }
}
