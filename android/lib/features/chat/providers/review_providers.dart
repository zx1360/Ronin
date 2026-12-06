// 近期回顾状态编排：管理服务端权威预设的本地镜像同步、历史流订阅与回顾 NDJSON 流式生成。

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/features/chat/services/chat_store.dart';
import 'package:torrid/features/chat/models/review_models.dart';
import 'package:torrid/features/chat/providers/chat_providers.dart';
import 'package:torrid/features/chat/services/ai_ndjson_stream.dart';
import 'package:torrid/features/chat/services/review_api_service.dart';
import 'package:torrid/features/essay/providers/essay_data_provider.dart';

part 'review_providers.g.dart';

/// 预设列表状态。
class ReviewPresetsState {
  /// 已按名称排序的预设（含本地镜像里读到的那份）。
  final List<ReviewPreset> presets;

  /// 正在与服务端同步。
  final bool syncing;

  /// 同步失败提示：列表仍可用（本地镜像），只是可能与服务端不一致。
  final String? error;

  const ReviewPresetsState({
    this.presets = const [],
    this.syncing = false,
    this.error,
  });

  ReviewPresetsState copyWith({
    List<ReviewPreset>? presets,
    bool? syncing,
    String? error,
    bool clearError = false,
  }) {
    return ReviewPresetsState(
      presets: presets ?? this.presets,
      syncing: syncing ?? this.syncing,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// 语气/角色预设：服务端权威 + 本地镜像。
///
/// 读：先用镜像（离线可用），再异步与服务端对齐；
/// 写：整体推送到服务端，成功后才用服务端返回的列表刷新镜像。
@Riverpod(keepAlive: true)
class ReviewPresetsController extends _$ReviewPresetsController {
  CancelToken? _refreshToken;

  @override
  ReviewPresetsState build() {
    // 监听 reviewApiProvider，切换或初次配置服务器地址后自动重新同步预设。
    final api = ref.watch(reviewApiProvider);
    final token = CancelToken();
    _refreshToken = token;
    ref.onDispose(() {
      token.cancel();
      if (identical(_refreshToken, token)) _refreshToken = null;
    });
    Future.microtask(
      () => _syncWith(api, loadCache: true, cancelToken: token),
    );
    return const ReviewPresetsState(syncing: true);
  }

  ChatStore get _store => ref.read(chatStoreProvider);

  /// 从服务端拉取并覆盖本地镜像；失败时保留镜像并如实提示。
  Future<void> refresh({bool loadCache = false}) async {
    if (state.syncing && !loadCache) return;
    _refreshToken?.cancel();
    final token = CancelToken();
    _refreshToken = token;
    await _syncWith(
      ref.read(reviewApiProvider),
      loadCache: loadCache,
      cancelToken: token,
    );
  }

  Future<void> _syncWith(
    ReviewApiService api, {
    required bool loadCache,
    required CancelToken cancelToken,
  }) async {
    if (!ref.mounted || !identical(_refreshToken, cancelToken)) return;
    state = state.copyWith(syncing: true, clearError: true);
    try {
      if (loadCache) {
        final cached = await _store.presets();
        if (!ref.mounted || !identical(_refreshToken, cancelToken)) return;
        state = state.copyWith(presets: cached);
      }
      final presets = await api.fetchPresets(cancelToken: cancelToken);
      if (!ref.mounted || !identical(_refreshToken, cancelToken)) return;
      await _store.replacePresets(presets);
      if (!ref.mounted || !identical(_refreshToken, cancelToken)) return;
      state = ReviewPresetsState(presets: _sorted(presets));
    } catch (e) {
      if (!ref.mounted ||
          !identical(_refreshToken, cancelToken) ||
          ApiClient.isCancelError(e)) {
        return;
      }
      state = state.copyWith(syncing: false, error: e.toString());
    }
  }

  /// 整体提交预设，以服务端返回的列表更新镜像，返回同步是否完成。
  Future<bool> save(List<ReviewPreset> presets) async {
    if (state.syncing) return false;
    state = state.copyWith(syncing: true, clearError: true);
    try {
      final saved = await ref.read(reviewApiProvider).savePresets(presets);
      if (!ref.mounted) return false;
      await _store.replacePresets(saved);
      if (!ref.mounted) return false;
      state = ReviewPresetsState(presets: _sorted(saved));
      return true;
    } catch (e) {
      if (!ref.mounted) return false;
      state = state.copyWith(syncing: false, error: e.toString());
      return false;
    }
  }

  /// 排序只为了展示稳定：镜像的读取顺序由数据库决定，不能反过来影响推送顺序。
  List<ReviewPreset> _sorted(List<ReviewPreset> items) =>
      [...items]..sort((a, b) => a.name.compareTo(b.name));
}

/// 监听本地保存的近期回顾历史列表（按生成时间倒序）。
final reviewHistoryProvider = StreamProvider.autoDispose<List<ReviewRecord>>(
  (ref) => ref.watch(chatStoreProvider).watchHistory(),
);

/// 当前视图中的回顾草稿与展示状态（流式过程增量更新于此，完成后写入本地历史）。
class ReviewDraftState {
  final String content;

  /// 服务端下发的"本次依据"确定性统计。
  final String stats;

  final bool streaming;
  final String? error;

  /// 一次性提示（如模型被抢占），展示后由页面清除。
  final String? notice;

  const ReviewDraftState({
    this.content = '',
    this.stats = '',
    this.streaming = false,
    this.error,
    this.notice,
  });

  bool get isEmpty => content.trim().isEmpty && stats.trim().isEmpty;

  ReviewDraftState copyWith({
    String? content,
    String? stats,
    bool? streaming,
    String? error,
    String? notice,
    bool clearError = false,
    bool clearNotice = false,
  }) {
    return ReviewDraftState(
      content: content ?? this.content,
      stats: stats ?? this.stats,
      streaming: streaming ?? this.streaming,
      error: clearError ? null : (error ?? this.error),
      notice: clearNotice ? null : (notice ?? this.notice),
    );
  }
}

/// 回顾生成控制器：拉取隐藏随笔排除清单、订阅回顾 NDJSON 流并在成功时落库历史。
///
/// 并发约束：通过 `identical(_cancelToken, cancelToken)` 防止被手动停止或切换历史后的旧流回写状态；
/// 中断（`aborted`）、取消或空正文不写入历史表。
@Riverpod(keepAlive: true)
class ReviewDraftController extends _$ReviewDraftController {
  CancelToken? _cancelToken;

  @override
  ReviewDraftState build() {
    ref.onDispose(() => _cancelToken?.cancel());
    return const ReviewDraftState();
  }

  /// 生成一次回顾；自动排除隐藏标签子树下的随笔，成功后写入本地历史。
  Future<void> generate({
    required ReviewPreset preset,
    required ReviewScope scope,
    String focus = '',
  }) async {
    if (state.streaming) return;

    final options = ref.read(chatOptionsControllerProvider);
    final today = DateTime.now();
    final cancelToken = CancelToken();
    _cancelToken = cancelToken;

    final buffer = StringBuffer();
    var stats = '';
    state = const ReviewDraftState(streaming: true);

    try {
      final hiddenEssays = await ref.read(essayStoreProvider).hiddenEssayIds();
      if (cancelToken.isCancelled) throw cancelToken.cancelError!;
      // API 先校验服务端随笔 v3 schema，再用同一取消令牌开启 NDJSON 流。
      final stream = ref
          .read(reviewApiProvider)
          .generate(
            request: {
              ...scope.toRequestFields(today),
              'exclude_essay_ids': hiddenEssays,
              'role': preset.role,
              'tone': preset.tone,
              if (focus.trim().isNotEmpty) 'focus': focus.trim(),
              // 回顾是一次性写作任务：思考链只是拖慢首字，端上也不展示
              ...options.toRequestFields(thinkOverride: false),
            },
            cancelToken: cancelToken,
          );

      await for (final event in stream) {
        if (!identical(_cancelToken, cancelToken)) return;
        if (cancelToken.isCancelled) throw cancelToken.cancelError!;
        switch (event.type) {
          case 'stats':
            stats = event.content;
            state = state.copyWith(stats: stats);
          case 'delta':
            buffer.write(event.content);
            state = state.copyWith(content: buffer.toString());
          case 'notice':
            state = state.copyWith(notice: event.content);
          case 'aborted':
            // 模型抢占后保留当前预览并提示，直接退出生成流程。
            state = state.copyWith(streaming: false, notice: event.error);
            return;
          case 'error':
            throw AiStreamException(event.error ?? '模型返回错误');
          default:
            break;
        }
      }

      if (!identical(_cancelToken, cancelToken)) return;
      if (cancelToken.isCancelled) throw cancelToken.cancelError!;
      final content = buffer.toString().trim();
      if (content.isEmpty) {
        state = state.copyWith(streaming: false, error: '模型没有返回内容');
        return;
      }
      // 流正常结束且正文非空时才保存，统计与生成时的预设名随正文入库。
      state = state.copyWith(content: content, streaming: false);
      await ref
          .read(chatStoreProvider)
          .addReview(
            ReviewRecord.create(
              presetName: preset.name,
              span: scope.describe(today),
              content: content,
              stats: stats,
            ),
          );
    } catch (e) {
      if (!identical(_cancelToken, cancelToken)) return;
      final cancelled = ApiClient.isCancelError(e);
      state = state.copyWith(
        streaming: false,
        error: cancelled ? null : e.toString(),
      );
    } finally {
      if (identical(_cancelToken, cancelToken)) _cancelToken = null;
    }
  }

  /// 停止接收增量并保留当前预览，跳过写入回顾历史。
  void stop() {
    _cancelToken?.cancel();
    _cancelToken = null;
    state = state.copyWith(streaming: false);
  }

  /// 清除已由页面展示的一次性通知。
  void clearNotice() => state = state.copyWith(clearNotice: true);

  /// 把一条历史回顾载入当前视图。
  void show(ReviewRecord record) {
    stop();
    state = ReviewDraftState(content: record.content, stats: record.stats);
  }
}
