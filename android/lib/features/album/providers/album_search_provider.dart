// 相册 AI 检索状态与控制器：支持自然语言/文字/文件名检索、以图搜图、按人物检索与分页加载。

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart' show DateTimeRange;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/core/utils/util.dart';
import 'package:torrid/features/album/models/ai_search_models.dart';
import 'package:torrid/features/album/services/ai_api_service.dart';
import 'package:torrid/features/gallery/models/media_asset.dart';
import 'package:torrid/features/album/providers/album_providers.dart';

part 'album_search_provider.g.dart';

/// 检索附加筛选条件（拍摄日期范围、媒体主类型、人工标签集合）。
class AlbumSearchFilters {
  final DateTimeRange? dates;
  final String mimeType;
  final Set<String> tagIds;

  const AlbumSearchFilters({
    this.dates,
    this.mimeType = '',
    this.tagIds = const {},
  });

  int get count =>
      (dates == null ? 0 : 1) +
      (mimeType.isEmpty ? 0 : 1) +
      (tagIds.isEmpty ? 0 : 1);
}

/// 检索页不可变 UI 状态；每次发起全新检索都会递增 [revision] 以重置网格滚动与多选状态。
class AlbumSearchState {
  final AiSearchMode mode;
  final bool loading;
  final bool loadingMore;
  final bool hasMore;
  final bool timeline;
  final bool includeDeleted;
  final AlbumSearchFilters filters;
  final String? error;
  final AiSearchResult result;
  final String queryText;
  final String subject;
  final int revision;

  const AlbumSearchState({
    this.mode = AiSearchMode.auto,
    this.loading = false,
    this.loadingMore = false,
    this.hasMore = false,
    this.timeline = false,
    this.includeDeleted = false,
    this.filters = const AlbumSearchFilters(),
    this.error,
    this.result = AiSearchResult.empty,
    this.queryText = '',
    this.subject = '',
    this.revision = 0,
  });

  AlbumSearchState copyWith({
    AiSearchMode? mode,
    bool? loading,
    bool? loadingMore,
    bool? hasMore,
    bool? timeline,
    bool? includeDeleted,
    AlbumSearchFilters? filters,
    String? error,
    bool clearError = false,
    AiSearchResult? result,
    String? queryText,
    String? subject,
    int? revision,
  }) => AlbumSearchState(
    mode: mode ?? this.mode,
    loading: loading ?? this.loading,
    loadingMore: loadingMore ?? this.loadingMore,
    hasMore: hasMore ?? this.hasMore,
    timeline: timeline ?? this.timeline,
    includeDeleted: includeDeleted ?? this.includeDeleted,
    filters: filters ?? this.filters,
    error: clearError ? null : error ?? this.error,
    result: result ?? this.result,
    queryText: queryText ?? this.queryText,
    subject: subject ?? this.subject,
    revision: revision ?? this.revision,
  );
}

typedef _AlbumQuery = ({
  String text,
  String subject,
  String? mediaId,
  String? personId,
});

/// 相册检索控制器，管理单笔在途请求取消、分页游标与外部编辑事件同步。
///
/// 状态流转与不变量：
/// - 任何新检索或筛选切换都通过 `_restart()` 取消上一笔 `_request`、归零 `_nextOffset` 并递增 `revision`；
/// - 订阅 [albumEditsProvider]：可见性变更（删除/恢复且未勾选含待删除）或请求进行中时整表重载，
///   其余元数据修改仅就地替换命中条目，标签变更仅在存在人工标签筛选时重载；
/// - 翻页若发现服务端实际返回的 `page.mode` 与首页不同（如语义检索中途恢复或降级），则整体 `reload()` 保证排序口径一致。
@riverpod
class AlbumSearchController extends _$AlbumSearchController {
  CancelToken? _request;
  int _nextOffset = 0;
  _AlbumQuery? _query;

  @override
  AlbumSearchState build() {
    ref.watch(aiApiProvider);
    ref.listen(albumEditsProvider.select((edits) => edits.media), (_, update) {
      if (update == null || (_query == null && state.filters.count == 0)) {
        return;
      }
      if ((update.changesVisibility && !state.includeDeleted) ||
          state.loading ||
          state.loadingMore) {
        unawaited(reload());
      } else {
        _updateAssets(update.assets);
      }
    });
    ref.listen(albumEditsProvider.select((edits) => edits.tagRevision), (
      _,
      __,
    ) {
      if (state.filters.tagIds.isNotEmpty) unawaited(reload());
    });
    ref.onDispose(() {
      _request?.cancel();
      _request = null;
      _query = null;
    });
    return const AlbumSearchState();
  }

  void _updateAssets(List<MediaAsset> assets) {
    final byId = {for (final asset in assets) asset.id: asset};
    final result = state.result;
    if (!result.hits.any((hit) => byId.containsKey(hit.id))) return;
    state = state.copyWith(
      result: AiSearchResult(
        mode: result.mode,
        total: result.total,
        hits: [
          for (final hit in result.hits)
            if (byId[hit.id] case final asset?)
              AiSearchHit(asset: asset, score: hit.score, sources: hit.sources)
            else
              hit,
        ],
      ),
    );
  }

  Future<void> search(
    String text, {
    AiSearchMode? mode,
    AlbumSearchFilters? filters,
  }) {
    final query = text.trim();
    _query = query.isEmpty
        ? null
        : (text: query, subject: '', mediaId: null, personId: null);
    return _restart(mode: mode, filters: filters);
  }

  Future<void> searchSimilar(MediaAsset asset) {
    final name = fileNameOf(asset.filePath);
    _query = (
      text: '',
      subject: '相似图 · $name',
      mediaId: asset.id,
      personId: null,
    );
    return reload();
  }

  Future<void> searchByPerson(AiPerson person) {
    _query = (
      text: '',
      subject: '人物 · ${person.displayName}',
      mediaId: null,
      personId: person.id,
    );
    return reload();
  }

  void clearResult() {
    _query = null;
    unawaited(_restart(filters: const AlbumSearchFilters()));
  }

  Future<void> setTimeline(bool value) => _restart(timeline: value);

  Future<void> setIncludeDeleted(bool value) => _restart(includeDeleted: value);

  Future<void> setFilters(AlbumSearchFilters filters) =>
      _restart(filters: filters);

  Future<void> reload() => _restart();

  Future<void> _restart({
    AiSearchMode? mode,
    bool? timeline,
    bool? includeDeleted,
    AlbumSearchFilters? filters,
  }) async {
    _request?.cancel();
    _request = null;
    _nextOffset = 0;
    final nextFilters = filters ?? state.filters;
    state = state.copyWith(
      mode: mode,
      timeline: timeline,
      includeDeleted: includeDeleted,
      filters: nextFilters,
      queryText: _query?.text ?? '',
      subject: _query?.subject ?? '',
      result: AiSearchResult.empty,
      revision: state.revision + 1,
      loading: _query != null || nextFilters.count > 0,
      loadingMore: false,
      hasMore: false,
      clearError: true,
    );
    await _fetchPage(append: false);
  }

  Future<void> loadMore() async {
    if (state.loading || state.loadingMore || !state.hasMore) return;
    await _fetchPage(append: true);
  }

  Future<void> _fetchPage({required bool append}) async {
    final query = _query;
    final filters = state.filters;
    if (query == null && filters.count == 0) return;
    final token = _request = CancelToken();
    // 纯筛选、人物查询或 auto 首页已降级为文字匹配时，锁定 keyword 模式避免无意义的语义尝试。
    final mode =
        query == null ||
            query.personId != null ||
            (append &&
                state.mode == AiSearchMode.auto &&
                state.result.mode == 'keyword')
        ? AiSearchMode.keyword
        : state.mode;
    state = state.copyWith(loadingMore: append, clearError: true);
    try {
      final page = await ref
          .read(aiApiProvider)
          .search(
            query?.text ?? '',
            mode: mode,
            mediaId: query?.mediaId,
            personId: query?.personId,
            timeline: state.timeline,
            includeDeleted: state.includeDeleted,
            tagIds: filters.tagIds,
            mimeType: filters.mimeType,
            from: filters.dates?.start,
            to: filters.dates?.end,
            offset: _nextOffset,
            cancelToken: token,
          );
      if (token.isCancelled) return;
      if (append && page.mode != state.result.mode) {
        await reload();
        return;
      }
      _nextOffset += page.hits.length;
      final byId = {
        if (append)
          for (final hit in state.result.hits) hit.id: hit,
        for (final hit in page.hits) hit.id: hit,
      };
      state = state.copyWith(
        result: AiSearchResult(
          hits: byId.values.toList(),
          total: page.total,
          mode: page.mode,
        ),
        loading: false,
        loadingMore: false,
        hasMore: page.hits.isNotEmpty && _nextOffset < page.total,
      );
    } catch (error) {
      if (token.isCancelled) return;
      state = state.copyWith(
        loading: false,
        loadingMore: false,
        error: aiFriendlyError(error),
      );
    } finally {
      if (identical(_request, token)) _request = null;
    }
  }
}
