// 跨端数据同步与备份编排器：统筹打卡、随笔、时迹与偏好的上传、增量拉取及附件原子落盘。

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/core/services/storage/app_database.dart';
import 'package:torrid/core/services/storage/user_data_sync.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/core/services/debug/logging_service.dart';
import 'package:torrid/core/services/io/io_service.dart';
import 'package:torrid/core/utils/util.dart';
import 'package:torrid/features/booklet/providers/providers.dart';
import 'package:torrid/features/essay/providers/essay_data_provider.dart';
import 'package:torrid/features/essay/services/essay_contract.dart';
import 'package:torrid/features/profile/second_page/data/models/transfer_progress.dart';
import 'package:torrid/features/profile/second_page/data/services/preferences_transfer.dart';
import 'package:torrid/features/profile/second_page/data/services/transfer_files.dart';
import 'package:torrid/features/trace/trace_backup.dart';
import 'package:torrid/features/trace/trace_store.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';
import 'package:torrid/providers/personalization/personalization_providers.dart';

part 'transfer_controller.g.dart';

const int _maxConcurrent = 5;
const int _maxRetries = 3;
const Duration _retryDelay = Duration(milliseconds: 300);

/// 管理单次串行数据传输（同步/备份）的 Riverpod 控制器。
///
/// 关键协议与顺序约束：
/// - 单任务串行：同一时刻仅允许一个传输执行，并通过 `ref.keepAlive()` 防止页面退出导致中途销毁。
/// - 模块策略：`booklet` 与 `essay` 均执行“先上传本地快照与缺失附件，再按主机游标拉取增量并同事务提交”；
///   `trace` 走手机端合并后上传修订备份；`preferences` 区分单向备份上传与远端全量恢复。
/// - 附件安全顺序：拉取阶段先校验路径边界并全部下载到 `TransferFiles.staged`，确认零失败且服务器连接未切换后，
///   再在 `TransferFiles.apply` 中完成图片切换与数据库/偏好落库，任意一步异常均自动回滚文件。
@riverpod
class TransferController extends _$TransferController {
  bool _running = false;

  @override
  TransferProgress build() => TransferProgress.idle();

  /// 执行指定方向与目标的数据传输；目标为 [TransferTarget.all] 时依次串行执行四个模块。
  Future<TransferResult> execute({
    required TransferType type,
    required TransferTarget target,
  }) async {
    if (_running) {
      return TransferResult.failed(message: '有传输任务正在进行中');
    }
    _running = true;
    final keepAlive = ref.keepAlive();
    final started = DateTime.now();
    final targets = target == TransferTarget.all
        ? [
            TransferTarget.booklet,
            TransferTarget.essay,
            TransferTarget.trace,
            TransferTarget.preferences,
          ]
        : [target];
    try {
      final client = ref.read(apiClientManagerProvider);
      final results = <TransferResult>[];
      for (final item in targets) {
        results.add(await (switch (item) {
          TransferTarget.trace => _syncTrace(type, client),
          TransferTarget.preferences when type == TransferType.backup =>
            _backup(item, client),
          _ => _sync(item, client),
        }));
      }
      return results.length == 1
          ? results.single
          : _combineResults(results, type, started);
    } finally {
      _running = false;
      keepAlive.close();
    }
  }

  /// 全量双向同步（打卡、随笔、时迹合并；偏好从服务端恢复）。
  Future<TransferResult> syncAll() =>
      execute(type: TransferType.sync, target: TransferTarget.all);

  /// 全量备份（打卡、随笔、时迹双向合并；偏好整体上传）。
  Future<TransferResult> backupAll() =>
      execute(type: TransferType.backup, target: TransferTarget.all);

  /// 在空闲状态下将进度卡片重置为初始隐藏状态。
  void reset() {
    if (!_running) state = TransferProgress.idle();
  }

  Future<TransferResult> _syncTrace(TransferType type, ApiClient client) async {
    final started = DateTime.now();
    _updateState(
      type: type,
      target: TransferTarget.trace,
      status: TransferStatus.inProgress,
      message: '正在合并时迹备份…',
    );
    try {
      await syncTraceBackup(
        ref.read(traceStoreProvider),
        client,
        checkConnection: () {
          if (!identical(ref.read(apiClientManagerProvider), client)) {
            throw const ApiException('服务器连接已切换，请重试同步');
          }
        },
      );
      _completeTransfer(true, '时迹已同步并备份');
      return TransferResult.success(
        message: '时迹已同步并备份',
        successCount: 1,
      )._withElapsed(started);
    } catch (error) {
      final message = ApiClient.mapError(error).message;
      _completeTransfer(false, '时迹同步失败', null, message);
      return TransferResult.failed(
        message: '时迹同步失败 · $message',
      )._withElapsed(started);
    }
  }

  // 随笔与打卡严格先上传本地改动再拉取服务端增量；若上传失败则终止拉取以免覆盖未提交内容。
  Future<TransferResult> _sync(TransferTarget target, ApiClient client) async {
    if (target != TransferTarget.preferences) {
      final result = await _backup(target, client);
      if (!result.success) return result;
    }
    return _pull(target, client);
  }

  Future<TransferResult> _pull(TransferTarget target, ApiClient client) async {
    final started = DateTime.now();
    _updateState(
      type: TransferType.sync,
      target: target,
      status: TransferStatus.preparing,
      message: '正在获取${target.displayName}数据...',
    );
    TransferFiles? files;
    try {
      final address = Uri.parse(client.baseUrl).authority;
      final db = ref.read(appDatabaseProvider);
      final cursor = target == TransferTarget.preferences
          ? 0
          : await db.syncCursor(address, target.name);
      Future<Response<dynamic>> fetch(int after) => client.get(
        '/API/user-data/sync/${target.name}',
        queryParams: {
          if (target != TransferTarget.preferences) 'sync_version': 2,
          if (target == TransferTarget.essay)
            'essay_schema_version': essaySchemaVersion,
          if (after > 0) 'after': after,
        },
      );

      Response<dynamic> response;
      var after = cursor;
      try {
        response = await fetch(cursor);
      } on DioException catch (error) {
        final payload = error.response?.data;
        // 服务端尚无偏好备份时视为安全空操作，保留本机偏好。
        if (target == TransferTarget.preferences &&
            error.response?.statusCode == 404 &&
            payload is Map &&
            payload['code'] == 'preferences_not_backed_up') {
          const message = '服务器尚未备份偏好，已保留本机设置';
          _completeTransfer(true, message);
          return TransferResult.success(message: message)._withElapsed(started);
        }
        // 游标失效（如服务端重建库）返回 409 invalid_sync_cursor，降级为 after=0 全量拉取。
        if (cursor == 0 ||
            error.response?.statusCode != 409 ||
            payload is! Map ||
            payload['code'] != 'invalid_sync_cursor') {
          rethrow;
        }
        after = 0;
        response = await fetch(after);
      }
      if (response.statusCode != 200 || response.data is! Map) {
        throw const FormatException('服务端返回了无效的数据对象');
      }
      final data = Map<String, dynamic>.from(response.data as Map);
      if (target == TransferTarget.essay) requireEssaySchema(data);
      final batch = target == TransferTarget.preferences
          ? null
          : UserDataBatch(target.name, data);
      if (batch != null && batch.cursor < after) {
        throw const FormatException('服务端同步游标倒退');
      }
      final relativeDir = target == TransferTarget.preferences
          ? 'preferences'
          : 'img_storage/${target.name}';
      final paths = switch (target) {
        TransferTarget.booklet =>
          await ref.read(bookletStoreProvider).syncImages(batch!),
        TransferTarget.essay =>
          await ref.read(essayStoreProvider).syncImages(batch!),
        TransferTarget.preferences => preferenceImagePaths(
          Map<String, dynamic>.from(data['preferences'] as Map),
        ),
        _ => throw StateError('该模块不使用附件传输'),
      };
      final images = _imagePaths(target, paths, relativeDir);
      final directory = await IoService.userDirectory(relativeDir);
      if (target != TransferTarget.preferences) {
        // 内容寻址/不可变附件若本机已存在非空文件则跳过重复下载；偏好图片始终全量同步以防覆盖更新。
        for (final key in images.keys.toList()) {
          final file = File(IoService.safePath(directory, key));
          if (await file.exists() && await file.length() > 0) {
            images.remove(key);
          }
        }
      }
      files = await TransferFiles.create(directory);
      final result = await _downloadImages(client, images, files.staged);
      if (!result.success) {
        _completeTransfer(false, result.message, result.failedItems);
        return result._withElapsed(started);
      }
      // 先将暂存图片切入目标目录再提交数据事务；若连接已切换或写库失败，TransferFiles 自动回滚图片。
      await files.apply(() async {
        if (!identical(ref.read(apiClientManagerProvider), client)) {
          throw StateError('服务器连接已切换，请重试同步');
        }
        switch (target) {
          case TransferTarget.booklet:
            await ref
                .read(bookletStoreProvider)
                .syncData(batch!, address: address);
          case TransferTarget.essay:
            await ref
                .read(essayStoreProvider)
                .syncData(batch!, address: address);
          case TransferTarget.preferences:
            await restorePreferences(
              Map<String, dynamic>.from(data['preferences'] as Map),
            );
          default:
            throw StateError('该模块不使用附件传输');
        }
      });
      if (target == TransferTarget.preferences) {
        ref.read(appSettingsProvider.notifier).refresh();
      }
      _completeTransfer(true, '${target.displayName}同步完成');
      return TransferResult.success(
        message: '${target.displayName}同步成功',
        successCount: images.length,
        elapsed: DateTime.now().difference(started),
      );
    } catch (e) {
      final message = ApiClient.mapError(e).message;
      AppLogger().error('${target.displayName}同步失败: $message');
      _completeTransfer(false, '${target.displayName}同步失败', null, message);
      return TransferResult.failed(
        message: '${target.displayName}同步失败: $message',
        elapsed: DateTime.now().difference(started),
      );
    } finally {
      await files?.dispose();
    }
  }

  // 校验附件路径严格位于模块允许目录层级内并无重名冲突，返回「本地相对路径 -> 服务端 `/static/` 相对路径」映射。
  Map<String, String> _imagePaths(
    TransferTarget target,
    Iterable<String> paths,
    String root,
  ) {
    final images = <String, String>{};
    final destinations = <String, String>{};
    for (final path in paths.where((path) => path.isNotEmpty)) {
      final local = path.replaceFirst(RegExp(r'^/'), '');
      final parts = p.posix.split(local);
      if (path.contains('\\') ||
          parts.any((part) => part == '.' || part == '..') ||
          !p.posix.isWithin(root, local) ||
          (target != TransferTarget.preferences && parts.length != 3) ||
          (target == TransferTarget.preferences &&
              (parts.length != 3 ||
                  !['background', 'sidebar', 'avatar'].contains(parts[1])))) {
        throw FormatException('图片路径不在模块目录内: $path');
      }
      final relative = p.posix.relative(local, from: root);
      final remote = target == TransferTarget.preferences
          ? 'img_storage/preferences/${p.basename(local)}'
          : local;
      if (destinations.putIfAbsent(remote, () => relative) != relative) {
        throw FormatException('图片文件名重复: $path');
      }
      images[relative] = remote;
    }
    return images;
  }

  Future<TransferResult> _backup(
    TransferTarget target,
    ApiClient client,
  ) async {
    final started = DateTime.now();
    _updateState(
      type: TransferType.backup,
      target: target,
      status: TransferStatus.preparing,
      message: '正在准备${target.displayName}备份...',
    );
    try {
      final snapshot = switch (target) {
        TransferTarget.booklet =>
          await ref.read(bookletStoreProvider).snapshot(),
        TransferTarget.essay => await ref.read(essayStoreProvider).snapshot(),
        TransferTarget.preferences => _preferenceSnapshot(),
        _ => throw StateError('该模块不使用附件传输'),
      };
      final root = target == TransferTarget.preferences
          ? 'preferences'
          : 'img_storage/${target.name}';
      final images = _imagePaths(target, snapshot.images, root);
      final directory = await IoService.userDirectory(root);
      final allFiles = <File>[];
      for (final key in images.keys) {
        final file = File(IoService.safePath(directory, key));
        if (await file.exists() && await file.length() > 0) allFiles.add(file);
      }
      final files = await _filterMissingFiles(client, allFiles, target.name);
      _updateProgress(total: files.length + 1, message: '正在备份数据...');
      final result = await _uploadData(
        client: client,
        path:
            '/API/user-data/${target == TransferTarget.preferences ? 'backup' : 'sync'}/${target.name}',
        jsonData: jsonEncode(snapshot.data),
        files: files,
      );
      _completeTransfer(
        result.success,
        '${target.displayName}: ${result.message}',
        null,
        result.success ? null : result.message,
      );
      return result._withElapsed(
        started,
        message: '${target.displayName}: ${result.message}',
      );
    } catch (e) {
      final message = ApiClient.mapError(e).message;
      AppLogger().error('${target.displayName}备份失败: $message');
      _completeTransfer(false, '${target.displayName}备份失败', null, message);
      return TransferResult.failed(
        message: '${target.displayName}备份失败: $message',
        elapsed: DateTime.now().difference(started),
      );
    }
  }

  // 向服务端探测已有附件以过滤重复上传；essay 必须通过 schema 版本校验故异常向上抛出，其余模块失败回退全量上传。
  Future<List<File>> _filterMissingFiles(
    ApiClient client,
    List<File> allFiles,
    String module,
  ) async {
    if (allFiles.isEmpty && module != 'essay') return allFiles;

    try {
      final filenames = allFiles.map((f) => p.basename(f.path)).toList();
      final resp = await client.postJson(
        "/API/user-data/check-images/$module",
        data: {
          "filenames": filenames,
          if (module == 'essay') 'essay_schema_version': essaySchemaVersion,
        },
      );

      if (module == 'essay') requireEssaySchema(resp.data);
      if (resp.statusCode != 200) return allFiles;

      final missing = (resp.data['missing'] as List?)
          ?.map((e) => e.toString())
          .toSet();
      if (missing == null) return allFiles;
      if (missing.isEmpty) return [];

      return allFiles
          .where((f) => missing.contains(p.basename(f.path)))
          .toList();
    } catch (e) {
      if (module == 'essay') rethrow;
      AppLogger().warning("检查服务端已有图片失败，回退全量上传: $e");
      return allFiles;
    }
  }

  Future<TransferResult> _downloadImages(
    ApiClient client,
    Map<String, String> images,
    Directory directory,
  ) async {
    _updateProgress(
      total: images.length,
      message: '正在下载图片...',
      status: TransferStatus.inProgress,
    );
    final failed = <FailedItem>[];
    for (final batch in chunks(images.entries.toList(), _maxConcurrent)) {
      final results = await Future.wait(
        batch.map((image) => _downloadImage(client, image, directory)),
      );
      for (var i = 0; i < results.length; i++) {
        if (results[i] != null) failed.add(results[i]!);
        _incrementProgress(p.basename(batch[i].key));
      }
    }
    return failed.isEmpty
        ? TransferResult.success(message: '图片下载完成', successCount: images.length)
        : TransferResult.failed(
            message: '${failed.length} 个文件下载失败，原数据已保留',
            successCount: images.length - failed.length,
            failedCount: failed.length,
            failedItems: failed,
          );
  }

  Future<FailedItem?> _downloadImage(
    ApiClient client,
    MapEntry<String, String> image,
    Directory directory,
  ) async {
    try {
      await ApiClient.retryTransient(
        () async {
          final response = await client.getBinary(
            Uri(path: '/static/${image.value}').toString(),
          );
          if (response.statusCode != 200 || response.data?.isEmpty != false) {
            throw StateError('图片响应无效: ${response.statusCode}');
          }
          final file = File(IoService.safePath(directory, image.key));
          await file.parent.create(recursive: true);
          await file.writeAsBytes(response.data!, flush: true);
        },
        retries: _maxRetries,
        delay: (_) => _retryDelay,
      );
      return null;
    } catch (error) {
      return FailedItem(
        name: image.key,
        path: image.value,
        error: ApiClient.mapError(error).message,
      );
    }
  }

  Future<TransferResult> _uploadData({
    required ApiClient client,
    required String path,
    required String jsonData,
    required List<File> files,
  }) async {
    try {
      _updateProgress(
        current: 0,
        message: '正在上传数据...',
        status: TransferStatus.inProgress,
      );

      int uploadedCount = 0;
      final resp = await client.postMultipart(
        path,
        fields: {'jsonData': jsonData},
        files: files,
        onSendProgress: (sent, total) {
          if (total > 0) {
            final progress = (sent / total * files.length).round();
            if (progress > uploadedCount) {
              uploadedCount = progress;
              _updateProgress(
                current: uploadedCount,
                currentMessage: '已上传 $uploadedCount/${files.length}',
              );
            }
          }
        },
      );

      if (resp.statusCode == 200 &&
          resp.data is Map &&
          resp.data['status'] == 'success') {
        return TransferResult.success(
          message: '上传成功',
          successCount: files.length + 1,
        );
      }
      return TransferResult.failed(
        message: '服务端未确认写入成功 (HTTP ${resp.statusCode})',
      );
    } catch (e) {
      return TransferResult.failed(
        message: '上传出错: ${ApiClient.mapError(e).message}',
      );
    }
  }

  void _updateState({
    required TransferType type,
    required TransferTarget target,
    required TransferStatus status,
    int total = 0,
    String message = '',
  }) {
    state = TransferProgress(
      type: type,
      target: target,
      status: status,
      total: total,
      current: 0,
      message: message,
      startTime: DateTime.now(),
    );
  }

  void _updateProgress({
    int? total,
    int? current,
    String? currentMessage,
    String? message,
    TransferStatus? status,
  }) {
    state = state.copyWith(
      total: total,
      current: current,
      currentMessage: currentMessage,
      message: message,
      status: status,
    );
  }

  void _incrementProgress(String currentMessage) {
    state = state.copyWith(
      current: state.current + 1,
      currentMessage: currentMessage,
      status: state.status == TransferStatus.preparing
          ? TransferStatus.inProgress
          : null,
    );
  }

  void _completeTransfer(
    bool success,
    String message, [
    List<FailedItem>? failedItems,
    String? errorMessage,
  ]) {
    state = state.copyWith(
      status: success ? TransferStatus.success : TransferStatus.failed,
      message: message,
      failedItems: failedItems,
      errorMessage: errorMessage,
      endTime: DateTime.now(),
    );
  }

  ({Map<String, dynamic> data, Iterable<String> images}) _preferenceSnapshot() {
    final settings = packPreferences();
    return (
      data: {'preferences': settings},
      images: preferenceImagePaths(settings),
    );
  }

  TransferResult _combineResults(
    List<TransferResult> results,
    TransferType type,
    DateTime startTime,
  ) {
    final totalSuccess = results.fold(0, (sum, r) => sum + r.successCount);
    final totalFailed = results.fold(0, (sum, r) => sum + r.failedCount);
    final allFailedItems = results.expand((r) => r.failedItems).toList();
    final allSuccess = results.every((r) => r.success);
    final typeName = type == TransferType.sync ? '同步' : '备份';

    state = TransferProgress(
      type: type,
      target: TransferTarget.all,
      status: allSuccess ? TransferStatus.success : TransferStatus.failed,
      total: state.total,
      current: state.current,
      currentMessage: state.currentMessage,
      message: allSuccess ? '全部数据$typeName成功' : '$typeName完成，部分失败',
      failedItems: allFailedItems,
      errorMessage: allSuccess
          ? null
          : results.where((r) => !r.success).map((r) => r.message).join('\n'),
      startTime: startTime,
      endTime: DateTime.now(),
    );

    return TransferResult(
      success: allSuccess,
      message: allSuccess
          ? '全部数据$typeName成功'
          : '$typeName完成，部分失败 (失败: $totalFailed)',
      successCount: totalSuccess,
      failedCount: totalFailed,
      failedItems: allFailedItems,
      elapsed: DateTime.now().difference(startTime),
    );
  }
}

extension _TransferResultExtension on TransferResult {
  TransferResult _withElapsed(DateTime startTime, {String? message}) {
    return TransferResult(
      success: success,
      message: message ?? this.message,
      successCount: successCount,
      failedCount: failedCount,
      failedItems: failedItems,
      elapsed: DateTime.now().difference(startTime),
    );
  }
}
