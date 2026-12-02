// Gallery 服务端 API 客户端与媒体 URL 构造工具（在线读写及离线写队列回传的统一入口）。

import 'package:dio/dio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/core/utils/serialization.dart';
import 'package:torrid/core/utils/util.dart';
import 'package:torrid/features/gallery/models/batch_data.dart';
import 'package:torrid/features/gallery/models/media_asset.dart';
import 'package:torrid/features/gallery/models/media_patch_intent.dart';
import 'package:torrid/features/gallery/models/media_tag_link.dart';
import 'package:torrid/features/gallery/models/tag.dart';
import 'package:torrid/features/gallery/services/gallery_database_service.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

part 'gallery_api_service.g.dart';

/// 构造带 `library_id` 与内容哈希版本号的画廊媒体 URL，避免编辑后命中旧图片缓存。
String galleryMediaUrl(
  String baseUrl,
  MediaAsset asset, {
  String type = 'file',
}) => '$baseUrl${galleryMediaPath(asset, type, cacheKey: true)}';

/// 构造不带对象元信息的画廊媒体路径（适用于仅持有 `mediaId` 的 AI/对话场景）。
String galleryMediaPathById(String mediaId, {String type = 'thumb'}) =>
    '/API/gallery/$mediaId/$type';

/// 构造仅凭 `mediaId` 访问的画廊媒体完整 URL。
String galleryMediaUrlById(
  String baseUrl,
  String mediaId, {
  String type = 'thumb',
}) => '$baseUrl${galleryMediaPathById(mediaId, type: type)}';

/// 构造画廊媒体相对 API 路径（可选附加 `library_id` 与 `v=<hash>` 缓存键）。
String galleryMediaPath(
  MediaAsset asset,
  String type, {
  bool cacheKey = false,
}) {
  final query = {
    if (asset.localLibraryId case final id?) 'library_id': id,
    if (cacheKey) 'v': asset.hash,
  };
  return Uri(
    path: '/API/gallery/${asset.id}/$type',
    queryParameters: query.isEmpty ? null : query,
  ).toString();
}

/// 服务端媒体分页查询结果。
typedef MediaQueryResult = ({
  List<MediaAsset> mediaAssets,
  List<MediaTagLink> mediaTagLinks,
  int total,
});

/// 提供基于当前活动网络客户端的 [GalleryApiService] 实例。
@Riverpod(keepAlive: true)
GalleryApiService galleryApi(Ref ref) {
  return GalleryApiService(ref.watch(apiClientManagerProvider));
}

/// Gallery 服务端接口封装（服务端权威的唯一写入口）。
///
/// 绑定 [libraryId] 时所有路由自动附加 `library_id` 查询参数以防跨图库误写；
/// 失败统一经 [ApiClient.guard] 映射为 [ApiException]。
class GalleryApiService {
  GalleryApiService(this._client, {this.libraryId});

  final ApiClient _client;
  final String? libraryId;

  ApiClient get client => _client;

  /// 为路由附加当前绑定的 `library_id` 查询参数（无绑定时原样返回）。
  String path(String route) => libraryId == null
      ? route
      : '$route?library_id=${Uri.encodeQueryComponent(libraryId!)}';

  /// 获取服务端当前激活图库 ID，用于离线工作副本单库绑定校验。
  Future<String> fetchLibraryId() => ApiClient.guard(() async {
    final Response response;
    try {
      response = await _client.get('/API/gallery/library');
    } on DioException catch (error) {
      if (error.response?.statusCode == 404) {
        throw const ApiException('请先升级 Monarch，再同步离线画廊');
      }
      rethrow;
    }
    final data = response.data;
    final id = data is Map ? data['library_id'] : null;
    if (id is! String || id.isEmpty) {
      throw const FormatException('服务器未返回图库标识，请更新后端');
    }
    return id;
  });

  /// 按操作类型回传单条离线队列记录，并校验服务端响应确认。
  ///
  /// 协议约束：发送前剥离本地辅助字段（`id`/`deleted_ids`/`affected_ids`）；
  /// `processed` 要求服务端回显 `request_id` 保证重试幂等；`tagDelete` 将 404 视为已删除。
  Future<void> sendOperation(GalleryOperation operation) => ApiClient.guard(() async {
    final body = Map<String, dynamic>.from(operation.body);
    final id = body.remove('id');
    body.remove('deleted_ids');
    body.remove('affected_ids');
    switch (operation.kind) {
      case 'patch':
      case 'processed':
        final response = await _client.patchJson(
          path('/API/gallery/media'),
          data: body,
        );
        final data = response.data as Map<String, dynamic>;
        if (operation.kind == 'processed' &&
            data['request_id'] != body['request_id']) {
          throw const FormatException('服务器不支持安全重试，请更新后端后重试回传');
        }
        final ids = _parseList(
          data['media_assets'],
          MediaAsset.fromJson,
        ).map((a) => a.id).toSet();
        if (!(body['media_ids'] as List).every(ids.contains)) {
          throw const FormatException('服务端未确认全部媒体');
        }
      case 'tags':
        final confirmed = await setMediaTags(
          body['media_id'] as String,
          (body['tag_ids'] as List).cast<String>(),
        );
        final expected = (body['tag_ids'] as List).toSet();
        if (confirmed.length != expected.length ||
            !confirmed.every(expected.contains)) {
          throw const FormatException('服务端未确认全部标签');
        }
      case 'tagCreate':
        final response = await _client.postJson(
          path('/API/gallery/tags'),
          data: {'id': id, ...body},
        );
        if (_tagOf(response.data)['id'] != id) {
          throw const FormatException('服务器不支持离线新建标签，请更新后端');
        }
      case 'tagUpdate':
        final response = await _client.putJson(
          path('/API/gallery/tags/$id'),
          data: body,
        );
        if (_tagOf(response.data)['id'] != id) {
          throw const FormatException('服务端未确认标签');
        }
      case 'tagDelete':
        try {
          await _client.delete(path('/API/gallery/tags/$id'));
        } catch (error) {
          if (ApiClient.mapError(error).statusCode != 404) rethrow;
        }
      default:
        throw StateError('未知画廊操作');
    }
  });

  Future<List<Tag>> fetchTags({CancelToken? cancelToken}) {
    return ApiClient.guard(() async {
      final resp = await _client.get(
        path('/API/gallery/tags'),
        cancelToken: cancelToken,
      );
      final data = resp.data as Map<String, dynamic>;
      return _parseList(data['tags'], Tag.fromJson);
    });
  }

  /// 新建标签
  Future<Tag> createTag({required String name, String? parentId}) {
    return ApiClient.guard(() async {
      final resp = await _client.postJson(
        path('/API/gallery/tags'),
        data: {'name': name, if (parentId != null) 'parent_id': parentId},
      );
      return Tag.fromJson(_tagOf(resp.data));
    });
  }

  /// 更新标签（改名/移动/收藏）, 未提供的参数不修改
  Future<Tag> updateTag(
    String id, {
    String? name,
    String? parentId,
    bool moveToRoot = false,
    bool? isFavorite,
  }) {
    return ApiClient.guard(() async {
      final body = <String, dynamic>{};
      if (name != null) body['name'] = name;
      if (moveToRoot) {
        body['parent_id'] = null;
      } else if (parentId != null) {
        body['parent_id'] = parentId;
      }
      if (isFavorite != null) body['is_favorite'] = isFavorite;

      final resp = await _client.putJson(
        path('/API/gallery/tags/$id'),
        data: body,
      );
      return Tag.fromJson(_tagOf(resp.data));
    });
  }

  /// 删除标签, 返回被级联删除的全部标签 ID（含子孙）
  Future<List<String>> deleteTag(String id) {
    return ApiClient.guard(() async {
      final resp = await _client.delete(path('/API/gallery/tags/$id'));
      final data = resp.data as Map<String, dynamic>;
      return [
        for (final e in (data['deleted_ids'] as List? ?? const []))
          e.toString(),
      ];
    });
  }

  // 媒体查询与操作

  /// 本机缓存不对应某个筛选结果的连续前段，按当前查询顺序跳过已有 ID。
  Future<BatchData> fetchUncachedBatch({
    required int limit,
    required Set<String> cachedIds,
    required Map<String, dynamic> filters,
    CancelToken? cancelToken,
  }) => ApiClient.guard(() async {
    final count = limit.clamp(1, 10000);
    final pageSize = count.clamp(200, 1000);
    final assets = <String, MediaAsset>{};
    final links = <MediaTagLink>[];
    var tags = <Tag>[];
    var offset = 0;
    while (assets.length < count) {
      final response = await _client.get(
        path('/API/gallery/batch'),
        queryParams: {...filters, 'limit': pageSize, 'offset': offset},
        cancelToken: cancelToken,
      );
      final page = BatchData.fromJson(response.data as Map<String, dynamic>);
      tags = page.tags;
      final selected = <String>{};
      for (final asset in page.medias) {
        if (assets.length == count) break;
        if (!cachedIds.contains(asset.id) && !assets.containsKey(asset.id)) {
          assets[asset.id] = asset;
          selected.add(asset.id);
        }
      }
      links.addAll(page.links.where((link) => selected.contains(link.mediaId)));
      offset += page.medias.length;
      if (page.medias.length < pageSize) break;
    }
    return BatchData(medias: assets.values.toList(), tags: tags, links: links);
  });

  /// 按标签/类型/删除状态查询媒体及其标签关联
  ///
  /// [vlmTags] 为服务端 AI 标签（只读，与人工标签互不影响）；仅在需要时传入，
  /// 不传时服务端不会触及 AI 层。
  Future<MediaQueryResult> queryMedia({
    List<String> tagIds = const [],
    bool includeDescendants = false,
    bool untagged = false,
    bool includeDeleted = false,
    List<String> vlmTags = const [],
    List<String> ids = const [],
    String? mimeType,
    DateTime? capturedBefore,
    int limit = 60,
    int offset = 0,
    String? sortBy,
    String? sortOrder,
    CancelToken? cancelToken,
  }) {
    return ApiClient.guard(() async {
      final params = <String, dynamic>{
        'limit': limit,
        'offset': offset,
        if (tagIds.isNotEmpty) 'tag_ids': tagIds.join(','),
        if (includeDescendants) 'include_descendants': true,
        if (untagged) 'untagged': true,
        if (includeDeleted) 'include_deleted': true,
        if (vlmTags.isNotEmpty) 'vlm_tags': vlmTags.join(','),
        if (ids.isNotEmpty) 'ids': ids.join(','),
        if (mimeType != null && mimeType.isNotEmpty) 'mime_type': mimeType,
        if (capturedBefore != null)
          'captured_before': dateToJson(capturedBefore),
        if (sortBy != null && sortBy.isNotEmpty) 'sort_by': sortBy,
        if (sortOrder != null && sortOrder.isNotEmpty) 'sort_order': sortOrder,
      };
      final resp = await _client.get(
        path('/API/gallery/media'),
        queryParams: params,
        cancelToken: cancelToken,
      );
      final data = resp.data as Map<String, dynamic>;
      return (
        mediaAssets: _parseList(data['media_assets'], MediaAsset.fromJson),
        mediaTagLinks: _parseList(
          data['media_tag_links'],
          MediaTagLink.fromJson,
        ),
        total: (data['total'] as num?)?.toInt() ?? 0,
      );
    });
  }

  Future<Set<String>> fetchAssignedTagIds(
    List<String> mediaIds, {
    CancelToken? cancelToken,
  }) async {
    final tags = <String>{};
    for (final batch in chunks(mediaIds, 100)) {
      final page = await queryMedia(
        ids: batch,
        includeDeleted: true,
        limit: batch.length,
        cancelToken: cancelToken,
      );
      tags.addAll(page.mediaTagLinks.map((link) => link.tagId));
    }
    return tags;
  }

  /// 全量替换单个媒体的标签集合（幂等, 返回服务端确认的标签集合）
  Future<List<String>> setMediaTags(String mediaId, List<String> tagIds) {
    return ApiClient.guard(() async {
      final resp = await _client.putJson(
        path('/API/gallery/media/$mediaId/tags'),
        data: {'tag_ids': tagIds},
      );
      final data = resp.data as Map<String, dynamic>;
      return [
        for (final e in (data['tag_ids'] as List? ?? const [])) e.toString(),
      ];
    });
  }

  /// 批量为多个媒体增删标签（幂等, 返回受影响行数）
  Future<int> batchMediaTags({
    required List<String> mediaIds,
    List<String> addTagIds = const [],
    List<String> removeTagIds = const [],
  }) {
    return ApiClient.guard(() async {
      final resp = await _client.postJson(
        path('/API/gallery/media/tags'),
        data: {
          'media_ids': mediaIds,
          'add_tag_ids': addTagIds,
          'remove_tag_ids': removeTagIds,
        },
      );
      final data = resp.data as Map<String, dynamic>;
      return (data['affected'] as num?)?.toInt() ?? 0;
    });
  }

  /// 更新媒体标注, 返回服务端更新后的行
  Future<List<MediaAsset>> patchMedia({
    required List<String> mediaIds,
    required MediaPatchIntent intent,
    bool onlySelected = false,
  }) {
    return ApiClient.guard(() async {
      final resp = await _client.patchJson(
        path(onlySelected ? '/API/gallery/media/selected' : '/API/gallery/media'),
        data: intent.toBody(mediaIds),
      );
      final data = resp.data as Map<String, dynamic>;
      return _parseList(data['media_assets'], MediaAsset.fromJson);
    });
  }

  // 解析辅助

  Map<String, dynamic> _tagOf(dynamic body) {
    final data = body as Map<String, dynamic>;
    return data['tag'] as Map<String, dynamic>;
  }

  List<T> _parseList<T>(
    dynamic raw,
    T Function(Map<String, dynamic>) fromJson,
  ) {
    if (raw == null) return const [];
    if (raw is! List) throw const FormatException('服务端返回了无效的画廊列表');
    return raw
        .map((e) => fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }
}
