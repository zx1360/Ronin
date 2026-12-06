// 服务端 AI 能力 API 客户端（/API/ai/*）：组合检索、人物/AI 标签、近重复与低价值清理、关联媒体。

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/core/utils/serialization.dart';
import 'package:torrid/features/album/models/ai_search_models.dart';
import 'package:torrid/features/album/models/deletion_review.dart';
import 'package:torrid/features/gallery/models/media_asset.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

/// 把 AI 接口错误转成用户能理解的提示。
///
/// 服务端未启用 AI 能力（AI_ENABLED=false）或 AI 表未初始化时统一返回 503。
String aiFriendlyError(Object error) {
  if (error is ApiException && error.statusCode == 503) {
    return '服务端未启用 AI 能力（或 AI 数据表未初始化），请在桌面端开启后重试';
  }
  return error.toString();
}

/// 服务端 AI 接口 Provider（`/API/ai/*`），随网络配置切换重建。
final aiApiProvider = Provider<AiApiService>((ref) {
  return AiApiService(ref.watch(apiClientManagerProvider));
});

/// 检索模式：与后端 `mode` 参数一致。
///
/// `auto`（智能）在有文本查询时走语义检索，语义链路不可用时自动退化为关键词，
/// 所以枚举里不单独暴露 `semantic`。
enum AiSearchMode {
  auto('auto', '智能'),
  keyword('keyword', '文字'),
  filename('filename', '文件名');

  const AiSearchMode(this.value, this.label);

  final String value;
  final String label;
}

/// 服务端 AI 接口封装；所有读写调用均经 [ApiClient.guard] 统一映射异常，
/// 读请求接受 [CancelToken] 以便页面切换或组件销毁时主动取消。
class AiApiService {
  AiApiService(this._client);

  final ApiClient _client;

  /// capabilityLabels 的 5 分钟短期内存缓存，避免错误提示重复拉取静态配置。
  ({Map<String, String> labels, DateTime at})? _capabilityLabels;

  /// 组合检索：[query] 为自然语言、关键词或文件名片段（文件名模式含扩展名）。
  ///
  /// 传入 [mediaId]（以图搜图）时强制走 `mode=semantic` 且忽略 `filename_only`；
  /// 语义检索默认一次性拉取 `semanticLimit=200` 候选以支撑相关度与时间线切换。
  Future<AiSearchResult> search(
    String query, {
    AiSearchMode mode = AiSearchMode.auto,
    String? mediaId,
    String? personId,
    bool timeline = false,
    bool includeDeleted = false,
    List<String> vlmTags = const [],
    Set<String> tagIds = const {},
    String? mimeType,
    DateTime? from,
    DateTime? to,
    int? limit,
    int offset = 0,
    CancelToken? cancelToken,
  }) {
    final text = query.trim();
    final semantic = mediaId != null || mode == AiSearchMode.auto;
    const semanticLimit = 200;
    return ApiClient.guard(() async {
      final resp = await _client.get(
        '/API/ai/search',
        cancelToken: cancelToken,
        queryParams: {
          if (text.isNotEmpty) 'q': text,
          'mode': mediaId == null ? mode.value : 'semantic',
          if (mediaId == null && mode == AiSearchMode.filename)
            'filename_only': true,
          if (semantic) 'semantic_limit': semanticLimit,
          if (mediaId != null) 'media_id': mediaId,
          if (personId != null) 'person_ids': personId,
          if (timeline) 'sort_by': 'captured_at',
          if (includeDeleted) 'include_deleted': true,
          if (vlmTags.isNotEmpty) 'vlm_tags': vlmTags.join(','),
          if (tagIds.isNotEmpty) ...{
            'tag_ids': tagIds.join(','),
            'include_descendants': true,
          },
          if (mimeType != null && mimeType.isNotEmpty) 'mime_type': mimeType,
          if (from != null) 'from': dateToJson(from),
          if (to != null) 'to': dateToJson(to),
          'limit': limit ?? (semantic ? semanticLimit : 60),
          'offset': offset,
        },
      );
      return AiSearchResult.fromJson(resp.data as Map<String, dynamic>);
    });
  }

  /// 人物分组列表。
  Future<List<AiPerson>> fetchPersons({CancelToken? cancelToken}) {
    return ApiClient.guard(() async {
      final resp = await _client.get(
        '/API/ai/persons',
        cancelToken: cancelToken,
      );
      final data = resp.data as Map<String, dynamic>;
      return [
        for (final item in (data['persons'] as List? ?? const []))
          if (item is Map<String, dynamic>) AiPerson.fromJson(item),
      ];
    });
  }

  /// AI 标签清单（含出现次数）。AI 层未初始化时由服务端返回 503，调用方据此隐藏入口。
  Future<List<AiTagCount>> fetchTags({
    int limit = 500,
    CancelToken? cancelToken,
  }) {
    return ApiClient.guard(() async {
      final resp = await _client.get(
        '/API/ai/tags',
        queryParams: {'limit': limit},
        cancelToken: cancelToken,
      );
      final data = resp.data as Map<String, dynamic>;
      return [
        for (final item in (data['tags'] as List? ?? const []))
          if (item is Map<String, dynamic>) AiTagCount.fromJson(item),
      ];
    });
  }

  /// 单个媒体的 AI 分析结果（描述 / 关键词 / OCR）。
  Future<AiMediaDetail> fetchMediaDetail(
    String mediaId, {
    CancelToken? cancelToken,
  }) {
    return ApiClient.guard(() async {
      final resp = await _client.get(
        '/API/ai/media/$mediaId',
        cancelToken: cancelToken,
      );
      return AiMediaDetail.fromJson(resp.data as Map<String, dynamic>);
    });
  }

  /// 计算并获取近重复图片分组。
  ///
  /// 服务端计算耗时且响应较大：设 5 分钟接收超时，取消检查后交由后台 isolate（[compute]）解码，
  /// 避免大体积 JSON 解析卡死主线程。
  Future<List<AlbumDuplicateGroup>> duplicates({CancelToken? cancelToken}) =>
      ApiClient.guard(() async {
        final response = await _client.getBinary(
          '/API/ai/duplicates',
          cancelToken: cancelToken,
          receiveTimeout: const Duration(minutes: 5),
        );
        if (cancelToken?.cancelError case final error?) throw error;
        return compute(_decodeDuplicates, response.data!);
      });

  /// 获取已标记为“保留”（移出近重复与低价值推荐）的媒体列表。
  Future<List<MediaAsset>> keptMedia({CancelToken? cancelToken}) =>
      ApiClient.guard(() async {
        final response = await _client.get(
          '/API/ai/duplicates/ignored',
          cancelToken: cancelToken,
        );
        return [
          for (final row in (response.data['media_assets'] as List? ?? const []))
            MediaAsset.fromJson(row as Map<String, dynamic>),
        ];
      });

  /// 批量将媒体移出（[keep] 为 true）或恢复参与（false）推荐删除筛选。
  Future<void> keepMedia(List<String> ids, {required bool keep}) =>
      ApiClient.guard(() async {
        await _client.postJson(
          '/API/ai/duplicates/${keep ? 'ignore' : 'unignore'}',
          data: {'media_ids': ids},
        );
      });

  /// 分页查询低价值清理候选与服务端队列状态（状态轮询可传 `limit: 1` 仅刷新队列计数）。
  Future<AlbumCleanupResults> cleanupResults({
    CancelToken? cancelToken,
    int offset = 0,
    int limit = 30,
  }) => ApiClient.guard(() async {
    final response = await _client.get(
      '/API/ai/cleanup',
      queryParams: {'offset': offset, 'limit': limit},
      cancelToken: cancelToken,
    );
    return AlbumCleanupResults.fromJson(response.data as Map<String, dynamic>);
  });

  /// 将最多 [limit] 条未处理媒体加入低价值筛选队列（0 表示全部），返回实际入队数。
  Future<int> scanCleanup(int limit) => ApiClient.guard(() async {
    final response = await _client.postJson(
      '/API/ai/cleanup/scan',
      data: {'limit': limit},
    );
    return response.data['enqueued'] as int;
  });

  /// 恢复已暂停的服务端 AI 处理队列。
  Future<void> resumeQueue() => ApiClient.guard(() async {
    await _client.postJson('/API/ai/resume', data: const {});
  });

  /// 重新入队所有失败的低价值清理任务。
  Future<void> retryCleanup() => ApiClient.guard(() async {
    await _client.postJson('/API/ai/retry', data: {'capability': 'cleanup'});
  });

  /// 查询指定媒体的同捆绑组成员及拍摄时间接近/画面相似的关联候选。
  Future<AiSearchResult> relatedMedia(String id, {CancelToken? cancelToken}) =>
      ApiClient.guard(() async {
        final response = await _client.get(
          '/API/ai/related/$id',
          cancelToken: cancelToken,
        );
        return AiSearchResult.fromJson(response.data as Map<String, dynamic>);
      });

  /// 能力标识 → 展示名（服务端下发），用于把错误里的能力标识换成可读名称。
  ///
  /// 结果缓存 5 分钟；取不到时返回空表，调用方原样显示标识即可，不影响功能。
  Future<Map<String, String>> capabilityLabels() async {
    final cached = _capabilityLabels;
    if (cached != null &&
        DateTime.now().difference(cached.at) < const Duration(minutes: 5)) {
      return cached.labels;
    }
    try {
      final resp = await _client.get('/API/ai/capabilities');
      final data = resp.data as Map<String, dynamic>;
      final labels = <String, String>{};
      for (final item in (data['capabilities'] as List? ?? const [])) {
        if (item is Map<String, dynamic>) {
          final id = (item['capability'] ?? '').toString();
          final label = (item['label'] ?? '').toString();
          if (id.isNotEmpty && label.isNotEmpty) labels[id] = label;
        }
      }
      _capabilityLabels = (labels: labels, at: DateTime.now());
      return labels;
    } catch (_) {
      return const {};
    }
  }
}

List<AlbumDuplicateGroup> _decodeDuplicates(Uint8List data) {
  final json = jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
  return [
    for (final item in (json['groups'] as List? ?? const []))
      AlbumDuplicateGroup.fromJson(item as Map<String, dynamic>),
  ];
}
