// 画廊离线写缓冲与写锁协调器，串行化本地写队列、后台退避回传与在线写入强一致门禁。

import 'dart:async';

import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/features/gallery/models/media_patch_intent.dart';
import 'package:torrid/features/gallery/services/gallery_api_service.dart';
import 'package:torrid/features/gallery/services/gallery_database_service.dart';

/// 画廊本地写队列与服务端顺序回传协调器。
///
/// 并发与一致性约束：
/// - [_localWrites] 串行链保证本地事务按入队顺序提交，且单次错误不中断后续入队；
/// - [_sending] 单飞锁 + [_timer] 指数退避（250ms/500ms/1000ms）后台顺序回传，每次发送前
///   校验客户端实例未切换，防止切服后跨主机误写；
/// - 已确认操作留在 `gallery_operations` 中，供「标记已处理」计算最远触及位置并在批次清理时删除。
class GalleryWriteBuffer {
  GalleryWriteBuffer({required this.db, required this.currentClient});

  final GalleryDatabaseService db;
  final ApiClient Function() currentClient;
  Future<void> _localWrites = Future.value();
  Future<bool>? _sending;
  Timer? _timer;
  bool _disposed = false;
  bool _locked = false;
  int _attempt = 0;

  Future<void> queueTags(String id, List<String> tags) =>
      queue('tags', {'media_id': id, 'tag_ids': tags.toSet().toList()});

  Future<void> queuePatch(List<String> ids, MediaPatchIntent patch) =>
      queue('patch', patch.toBody(ids));

  /// 将操作快照排入本地串行事务链，落库后触发后台回传。
  Future<void> queue(String kind, Map<String, dynamic> body) {
    if (_locked || _disposed) return Future.error(StateError('正在回传，请稍后操作'));
    // 浅拷贝列表字段，防止调用方在异步落库前修改传入集合。
    final snapshot = {
      for (final entry in body.entries)
        entry.key: entry.value is List
            ? List<dynamic>.from(entry.value as List)
            : entry.value,
    };
    final next = _localWrites.then((_) async {
      await db.recordOperation(kind, snapshot);
      retry();
    });
    _localWrites = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  /// 重置退避计数并尽快调度一次后台回传。
  void retry() {
    _attempt = 0;
    _scheduleRetry();
  }

  void _scheduleRetry() {
    _timer?.cancel();
    if (_disposed || _locked || currentClient().baseUrl.isEmpty) return;
    _timer = Timer(Duration(milliseconds: 250 * (1 << _attempt)), () async {
      if (!await _flushInBackground() && _attempt++ < 2) _scheduleRetry();
    });
  }

  Future<bool> _flushInBackground() async {
    await _localWrites;
    while (!_disposed && !_locked) {
      final client = currentClient();
      if (client.baseUrl.isEmpty) return true;
      final sending = _sending ??= _flushPending(
        client,
      ).whenComplete(() => _sending = null);
      if (!await sending) return false;
      await _localWrites;
      if ((await db.operations(pendingOnly: true, limit: 1)).isEmpty) {
        return true;
      }
    }
    return true;
  }

  Future<bool> _flushPending(ApiClient client) async {
    try {
      if ((await db.operations(pendingOnly: true, limit: 1)).isNotEmpty) {
        await _drain(await _boundApi(client));
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _drain(GalleryApiService api) async {
    while (!_disposed) {
      if (!identical(api.client, currentClient())) {
        throw StateError('服务器连接已切换，请重试');
      }
      final pending = await db.operations(pendingOnly: true, limit: 1);
      if (pending.isEmpty) return;
      final operation = pending.first;
      await api.sendOperation(operation);
      await db.acknowledge(operation.seq);
    }
  }

  Future<GalleryApiService> _boundApi(ApiClient client) async {
    final id = await GalleryApiService(client).fetchLibraryId();
    if (_disposed || !identical(client, currentClient())) {
      throw StateError('服务器连接已切换，请重试');
    }
    await db.bindLibrary(id);
    return GalleryApiService(client, libraryId: id);
  }

  /// 冻结本地新写入并等待在途本地事务与后台发送全部结束；调用方须成对调用 [unlock]。
  Future<void> lock() async {
    if (_locked) throw StateError('已有回传操作正在执行');
    _locked = true;
    _timer?.cancel();
    await _localWrites;
    await _sending;
  }

  /// 加锁并排空所有待回传操作，失败时自动解锁。
  ///
  /// 用于批次下载、标记已处理与在线相册写入前的顺序回传门禁（依赖 `library_id`、`request_id`
  /// 幂等键与服务端事务返回确认）；[requireConnection] 为 false 且本地无未回传操作或未完成
  /// `processed` 批次时允许离线通过（如纯本地清空缓存）。
  Future<GalleryApiService> confirmAndLock({
    bool requireConnection = true,
  }) async {
    await lock();
    try {
      final client = currentClient();
      if (!requireConnection) {
        final hasUnfinished = (await db.operations()).any(
          (op) => !op.synced || op.kind == 'processed',
        );
        if (!hasUnfinished) return GalleryApiService(client);
      }
      if (client.baseUrl.isEmpty) {
        throw StateError('请先配置服务器地址，本机修改已保留');
      }
      final api = await _boundApi(client);
      await _drain(api);
      return api;
    } catch (_) {
      unlock();
      rethrow;
    }
  }

  /// 释放写锁并恢复后台回传调度。
  void unlock() {
    _locked = false;
    retry();
  }

  /// 在写锁与一致性校验保护下执行在线写入；存在未完成 `processed` 记录时拒绝写入。
  Future<T> writeOnline<T>(Future<T> Function(GalleryApiService) action) async {
    final api = await confirmAndLock();
    try {
      if ((await db.operations()).any((op) => op.kind == 'processed')) {
        throw StateError('请先重试完成上次的标记已处理');
      }
      return await action(api);
    } finally {
      unlock();
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }
}

/// 在线相册写操作的瞬态网络重试包装（最多重试 2 次，退避 400ms / 800ms）。
Future<T> retryServerWrite<T>(Future<T> Function() action) =>
    ApiClient.retryTransient(
      action,
      retries: 2,
      delay: (retry) => Duration(milliseconds: 400 * retry),
    );
