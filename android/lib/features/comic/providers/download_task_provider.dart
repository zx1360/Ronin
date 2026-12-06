// 漫画离线下载任务调度器：维护持久化任务队列、并发限流、文件级断点续传、原子落盘与退避重试。

import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import 'package:torrid/core/services/debug/logging_service.dart';
import 'package:torrid/core/services/io/io_service.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/core/utils/util.dart';
import 'package:torrid/features/comic/models/chapter_info.dart';
import 'package:torrid/features/comic/models/comic_download_task.dart';
import 'package:torrid/features/comic/models/comic_info.dart';
import 'package:torrid/features/comic/services/comic_store.dart';
import 'package:torrid/features/comic/services/comic_storage.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

/// 漫画下载任务队列状态入口。
final comicDownloadTasksProvider =
    NotifierProvider<ComicDownloadTaskNotifier, List<ComicDownloadTask>>(
      ComicDownloadTaskNotifier.new,
    );

/// 协调漫画离线下载生命周期的状态管理器。
///
/// 核心约束：
/// - 并发上限：最多同时下载 [_maxConcurrentComics] 部漫画，每部内最多 [_maxConcurrentImagesPerComic] 张图片并发。
/// - 断点续传：通过跳过本地已存在且非空的图片文件实现；单张图片使用 `IoService.writeAtomically` 落盘，
///   防止中断写出半截文件误导续传跳过检查。
/// - 状态流转：`queued -> running -> completed | paused | canceled | retryWaiting -> queued | failed`。
///   应用重启时上次遗留的 `running` 任务自动回退为 `queued` 继续执行。
/// - 收尾顺序：全部图片落盘后先原子写 `comic.json`，再次校验未暂停/取消后写 Drift 目录，最后置 `completed`。
class ComicDownloadTaskNotifier extends Notifier<List<ComicDownloadTask>> {
  @override
  List<ComicDownloadTask> build() {
    ref.onDispose(_dispose);
    return const [];
  }

  static const int _maxConcurrentComics = 2;
  static const int _maxConcurrentImagesPerComic = 3;
  static const int _maxTaskRetryCount = 5;
  static const int _maxImageRetryRounds = 2;

  ComicStore get _store => ref.read(comicStoreProvider);

  /// 初始化只执行一次；并发调用者共享同一个 Future，失败时重置以允许重试。
  Future<void>? _initFuture;
  bool _isScheduling = false;

  final Set<String> _runningTaskIds = <String>{};
  final Map<String, Future<void>> _runningTasks = {};
  final Map<String, List<CancelToken>> _taskCancelTokens = {};

  // 仅在存在 retryWaiting 任务时挂单次定时器，空闲时无轮询开销。
  Timer? _retryTimer;
  Timer? _persistTimer;

  /// 预载持久化任务队列；并发调用共享同一次初始化，避免后到调用者读到空列表。
  Future<void> initialize() => _initFuture ??= _loadPersistedTasks().catchError(
    (Object error, StackTrace stack) {
      _initFuture = null;
      Error.throwWithStackTrace(error, stack);
    },
  );

  Future<void> _loadPersistedTasks() async {
    final saved = await _store.downloads();
    if (!ref.mounted) return;

    final now = _nowMs;
    // 应用重启时，上次中断遗留的运行中任务恢复为排队中以继续断点续传。
    state = saved.map((task) {
      if (task.status == ComicDownloadTaskStatus.running) {
        return task.copyWith(
          status: ComicDownloadTaskStatus.queued,
          updatedAtMs: now,
          clearErrorMessage: true,
          clearNextRetryAtMs: true,
        );
      }
      return task;
    }).toList();

    await _persistNow();
    _schedule();
  }

  /// 将漫画加入下载队列；若同漫画已有非终态任务则返回 `null`，否则替换同漫画历史终态记录。
  Future<ComicDownloadTask?> enqueueComic({
    required ComicInfo comicInfo,
  }) async {
    await initialize();

    final running = _firstTaskWhere(
      (task) => task.comicId == comicInfo.id && !task.isTerminal,
    );
    if (running != null) {
      return null;
    }

    // 持久化表以 comic_id 为主键，同漫画仅保留最新任务，同时避免历史记录占满队列。
    state = state.where((task) => task.comicId != comicInfo.id).toList();

    final task = ComicDownloadTask.newTask(
      taskId: generateId(),
      comicId: comicInfo.id,
      comicName: comicInfo.comicName,
      coverImage: comicInfo.coverImage,
    );
    state = [task, ...state];

    await _persistNow();
    _schedule();
    return task;
  }

  /// 暂停指定任务并中止其进行中的网络请求（已落盘图片保留供后续续传）。
  Future<void> pauseTask(String taskId) async {
    await initialize();
    final task = _taskById(taskId);
    if (task == null) return;
    final wasRunning = task.status == ComicDownloadTaskStatus.running;

    // 先切换状态再触发取消，确保 Dio 取消异常分支通过状态判定为 paused 而非 canceled。
    _updateTask(
      taskId,
      (old) => old.copyWith(
        status: ComicDownloadTaskStatus.paused,
        updatedAtMs: _nowMs,
      ),
    );
    if (wasRunning) {
      _cancelTokensForTask(taskId, reason: 'pause');
    }
  }

  /// 恢复暂停、失败或等待重试的任务，重置重试计数并立即重新参与调度。
  Future<void> resumeTask(String taskId) async {
    await initialize();
    final task = _taskById(taskId);
    if (task == null || !task.canResume) return;

    _updateTask(
      taskId,
      (old) => old.copyWith(
        status: ComicDownloadTaskStatus.queued,
        retryCount: 0,
        clearErrorMessage: true,
        clearNextRetryAtMs: true,
        updatedAtMs: _nowMs,
      ),
    );
    _schedule();
  }

  /// 取消下载任务；[deleteLocalFiles] 为 `true` 时等待进行中协程收敛后清理磁盘文件与目录记录。
  Future<void> cancelTask(
    String taskId, {
    bool deleteLocalFiles = false,
  }) async {
    await initialize();
    final task = _taskById(taskId);
    if (task == null) return;

    _updateTask(
      taskId,
      (old) => old.copyWith(
        status: ComicDownloadTaskStatus.canceled,
        updatedAtMs: _nowMs,
        clearNextRetryAtMs: true,
      ),
    );
    _cancelTokensForTask(taskId, reason: 'cancel');

    if (deleteLocalFiles) {
      await deleteLocalComic(
        await _store.comic(task.comicId) ??
            ComicInfo(
              id: task.comicId,
              comicName: task.comicName,
              coverImage: '',
              chapterCount: 0,
              imageCount: 0,
            ),
      );
    }
  }

  /// 删除本地漫画：先取消并等待该漫画所有活跃下载任务退出，再删除磁盘目录与 Drift 记录，防止并发落盘残留文件。
  Future<void> deleteLocalComic(ComicInfo comic) async {
    await initialize();
    final tasks = state.where((task) => task.comicId == comic.id).toList();
    for (final task in tasks) {
      await cancelTask(task.taskId);
      await _runningTasks[task.taskId];
    }
    await deleteComicFiles(
      comic,
      await _store.comics(),
      await _store.chapters(),
    );
    await _store.removeComic(comic.id);
  }

  /// 移除单条已结束的任务记录。
  Future<void> removeTask(String taskId) async {
    await initialize();
    final task = _taskById(taskId);
    if (task == null || !task.isTerminal) return;

    state = state.where((item) => item.taskId != taskId).toList();
    await _persistNow();
    _schedule();
  }

  /// 清空全部已结束（完成/失败/取消）的任务记录。
  Future<void> clearFinishedTasks() async {
    await initialize();
    state = state.where((task) => !task.isTerminal).toList();
    await _persistNow();
  }

  // 通过微任务串行挑选待执行任务，避免同步重入超过并发上限。
  void _schedule() {
    if (!ref.mounted) return;
    if (_initFuture == null || _isScheduling) return;

    _isScheduling = true;
    Future<void>(() async {
      try {
        while (_runningTaskIds.length < _maxConcurrentComics) {
          final next = _pickNextRunnableTask();
          if (next == null) break;

          // 启动前先占用漫画任务槽位，暂停后立即恢复也要等旧 worker 释放槽位。
          _runningTaskIds.add(next.taskId);
          _updateTask(
            next.taskId,
            (old) => old.copyWith(
              status: ComicDownloadTaskStatus.running,
              clearErrorMessage: true,
              clearNextRetryAtMs: true,
              updatedAtMs: _nowMs,
            ),
          );
          final running = _runTask(next.taskId);
          _runningTasks[next.taskId] = running;
          unawaited(
            running.whenComplete(() => _runningTasks.remove(next.taskId)),
          );
        }
      } finally {
        _isScheduling = false;
        _setupRetryTimer();
      }
    });
  }

  ComicDownloadTask? _pickNextRunnableTask() {
    final now = _nowMs;
    final candidates = state.where((task) {
      if (_runningTaskIds.contains(task.taskId)) return false;
      if (task.status == ComicDownloadTaskStatus.queued) return true;
      if (task.status == ComicDownloadTaskStatus.retryWaiting) {
        final retryAt = task.nextRetryAtMs ?? 0;
        return retryAt <= now;
      }
      return false;
    }).toList()..sort((a, b) => a.createdAtMs.compareTo(b.createdAtMs));

    return candidates.isEmpty ? null : candidates.first;
  }

  Future<void> _runTask(String taskId) async {
    try {
      await _downloadComic(taskId);
    } on _TaskPausedException {
      // 暂停与取消通过内部哨兵异常中断协程，状态已由操作入口提前落定。
    } on _TaskCanceledException {
      // 取消流程同上，不计入失败重试。
    } catch (e, st) {
      if (!ref.mounted) return;
      AppLogger().error('漫画下载任务失败: $taskId, error: $e');
      AppLogger().error(st.toString());

      final task = _taskById(taskId);
      if (task == null) return;
      if (task.status == ComicDownloadTaskStatus.paused ||
          task.status == ComicDownloadTaskStatus.canceled) {
        return;
      }

      final apiError = ApiClient.mapError(e);
      final nextRetryCount = task.retryCount + 1;
      if (ApiClient.isTransientError(e) &&
          nextRetryCount <= _maxTaskRetryCount) {
        // 瞬态错误按 5s * retryCount 线性退避（上限 180s）转入等待重试。
        final waitSeconds = min(180, 5 * nextRetryCount);
        final nextRetryAt = DateTime.now()
            .add(Duration(seconds: waitSeconds))
            .millisecondsSinceEpoch;
        _updateTask(
          taskId,
          (old) => old.copyWith(
            status: ComicDownloadTaskStatus.retryWaiting,
            retryCount: nextRetryCount,
            nextRetryAtMs: nextRetryAt,
            errorMessage: apiError.message,
            updatedAtMs: _nowMs,
          ),
        );
      } else {
        _updateTask(
          taskId,
          (old) => old.copyWith(
            status: ComicDownloadTaskStatus.failed,
            retryCount: nextRetryCount,
            errorMessage: apiError.message,
            clearNextRetryAtMs: true,
            updatedAtMs: _nowMs,
          ),
        );
      }
    } finally {
      _runningTaskIds.remove(taskId);
      _taskCancelTokens.remove(taskId);
      if (ref.mounted) {
        await _persistNow();
        _schedule();
      }
    }
  }

  Future<void> _downloadComic(String taskId) async {
    _assertTaskRunning(taskId);
    final task = _taskById(taskId);
    if (task == null) {
      throw _TaskCanceledException();
    }

    final apiClient = ref.read(apiClientManagerProvider);

    final manifestToken = CancelToken();
    _registerCancelToken(taskId, manifestToken);

    List<dynamic> manifestRows;
    try {
      final response = await apiClient.get(
        "/API/comic/download/${task.comicId}",
        cancelToken: manifestToken,
      );
      if (response.statusCode != 200 || response.data is! List) {
        throw Exception('获取下载清单失败');
      }
      manifestRows = response.data as List<dynamic>;
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        _throwByTaskStatus(taskId);
      }
      rethrow;
    } finally {
      _unregisterCancelToken(taskId, manifestToken);
    }

    _assertTaskRunning(taskId);

    final chapters = <ChapterInfo>[];
    for (final row in manifestRows) {
      final chapter = ChapterInfo.fromJson(
        Map<String, dynamic>.from(row as Map),
      );
      final images = chapter.images
          .map((image) => Map<String, dynamic>.from(image))
          .toList();
      chapters.add(chapter.copyWith(images: images));
    }
    chapters.sort((a, b) => a.chapterIndex.compareTo(b.chapterIndex));

    final comicRootRelative = comicDownloadPath(task.comicId);
    final comicDirectory = await IoService.offlineDirectory(comicRootRelative);

    final pendingJobs = <_ImageDownloadJob>[];
    final chapterRemaining = <String, int>{};

    int totalImages = 0;
    int downloadedImages = 0;
    int completedChapters = 0;

    // 扫描已落盘的非空图片以实现断点续传，同时原地将 image['path'] 改写为本机绝对路径。
    for (final chapter in chapters) {
      _assertTaskRunning(taskId);
      final chapterDirRelative = path.posix.join(comicRootRelative, chapter.id);
      await IoService.offlineDirectory(chapterDirRelative);

      int missingInChapter = 0;
      for (final image in chapter.images) {
        totalImages++;
        final remotePath = image['path']?.toString() ?? '';
        final fileName = path.basename(remotePath);
        final relativePath = path.posix.join(chapterDirRelative, fileName);
        final localFile = await IoService.offlineFile(relativePath);
        final localPath = localFile.path;
        if (await localFile.exists() && await localFile.length() > 0) {
          image['path'] = localPath;
          downloadedImages++;
          continue;
        }

        // 缺失或零字节的目标文件重新下载，成功后由原子写入替换。
        missingInChapter++;
        pendingJobs.add(
          _ImageDownloadJob(
            chapterId: chapter.id,
            chapterName: chapter.dirName,
            remotePath: remotePath,
            relativePath: relativePath,
            localPath: localPath,
            imageRef: image,
          ),
        );
      }

      chapterRemaining[chapter.id] = missingInChapter;
      if (missingInChapter == 0) {
        completedChapters++;
      }
    }

    _updateTask(
      taskId,
      (old) => old.copyWith(
        totalChapters: chapters.length,
        completedChapters: completedChapters,
        totalImages: totalImages,
        downloadedImages: downloadedImages,
        currentChapterName: chapters.isNotEmpty ? chapters.first.dirName : '',
        clearErrorMessage: true,
        updatedAtMs: _nowMs,
      ),
    );

    if (pendingJobs.isNotEmpty) {
      var remainingJobs = pendingJobs;
      // 仅对瞬态失败的图片在任务内补跑至多 _maxImageRetryRounds 轮，非瞬态错误立即终止本任务。
      for (int round = 0; round <= _maxImageRetryRounds; round++) {
        _assertTaskRunning(taskId);
        if (remainingJobs.isEmpty) break;

        final failedThisRound = <_ImageDownloadJob>[];
        await _runWithConcurrency<_ImageDownloadJob>(
          items: remainingJobs,
          concurrency: _maxConcurrentImagesPerComic,
          action: (job) async {
            _assertTaskRunning(taskId);
            try {
              await _downloadImage(
                taskId: taskId,
                job: job,
                apiClient: apiClient,
              );

              downloadedImages++;
              final nextRemaining = (chapterRemaining[job.chapterId] ?? 1) - 1;
              chapterRemaining[job.chapterId] = nextRemaining;
              if (nextRemaining == 0) {
                completedChapters++;
              }

              _updateTask(
                taskId,
                (old) => old.copyWith(
                  downloadedImages: downloadedImages,
                  completedChapters: completedChapters,
                  currentChapterName: job.chapterName,
                  clearErrorMessage: true,
                  updatedAtMs: _nowMs,
                ),
              );
            } on _TaskPausedException {
              rethrow;
            } on _TaskCanceledException {
              rethrow;
            } catch (e) {
              if (!ApiClient.isTransientError(e)) rethrow;
              failedThisRound.add(job);
            }
          },
        );

        remainingJobs = failedThisRound;
        if (remainingJobs.isNotEmpty && round < _maxImageRetryRounds) {
          await Future.delayed(Duration(seconds: 1 + round));
        }
      }

      if (remainingJobs.isNotEmpty) {
        throw Exception('仍有${remainingJobs.length}张图片下载失败');
      }
    }

    _assertTaskRunning(taskId);

    final comic =
        (await _store.comic(task.comicId) ??
                ComicInfo(
                  id: task.comicId,
                  comicName: task.comicName,
                  coverImage: task.coverImage,
                  chapterCount: 0,
                  imageCount: 0,
                ))
            .copyWith(
              comicName: task.comicName,
              chapterCount: chapters.length,
              imageCount: totalImages,
              coverImage:
                  chapters
                          .expand((chapter) => chapter.images)
                          .firstOrNull?['path']
                      as String?,
            );
    // 先落盘 comic.json 再写 Drift：确保目录重扫时即可识别，且入库前再检一次取消状态。
    await writeComicIndex(comicDirectory, comic, chapters);
    _assertTaskRunning(taskId);

    await _store.saveComic(comic, chapters);

    _updateTask(
      taskId,
      (old) => old.copyWith(
        status: ComicDownloadTaskStatus.completed,
        totalChapters: chapters.length,
        completedChapters: chapters.length,
        totalImages: totalImages,
        downloadedImages: totalImages,
        currentChapterName: chapters.isNotEmpty ? chapters.last.dirName : '',
        retryCount: 0,
        clearErrorMessage: true,
        clearNextRetryAtMs: true,
        updatedAtMs: _nowMs,
      ),
    );
  }

  Future<void> _downloadImage({
    required String taskId,
    required _ImageDownloadJob job,
    required ApiClient apiClient,
  }) async {
    final token = CancelToken();
    _registerCancelToken(taskId, token);

    try {
      final response = await apiClient.getBinary(
        '/static/${job.remotePath}',
        cancelToken: token,
      );
      if (response.statusCode != 200 || response.data?.isNotEmpty != true) {
        throw Exception('图片下载失败');
      }
      // 原子写临时文件后重命名，避免中断产生 0 字节或截断图片破坏断点续传判断。
      await IoService.writeAtomically(
        await IoService.offlineFile(job.relativePath),
        response.data!,
      );
      job.imageRef['path'] = job.localPath;
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        _throwByTaskStatus(taskId);
      }
      rethrow;
    } finally {
      _unregisterCancelToken(taskId, token);
    }
  }

  // 每轮由固定数量的 worker 共享待下载列表，单部漫画的图片并发由调用方限额。
  Future<void> _runWithConcurrency<T>({
    required List<T> items,
    required int concurrency,
    required Future<void> Function(T item) action,
  }) async {
    if (items.isEmpty) return;

    int index = 0;

    Future<void> worker() async {
      while (true) {
        if (index >= items.length) {
          return;
        }
        final current = items[index];
        index++;
        await action(current);
      }
    }

    final workerCount = min(concurrency, items.length);
    await Future.wait(List.generate(workerCount, (_) => worker()));
  }

  void _assertTaskRunning(String taskId) {
    final task = _taskById(taskId);
    if (task == null || task.status == ComicDownloadTaskStatus.canceled) {
      throw _TaskCanceledException();
    }
    if (task.status == ComicDownloadTaskStatus.paused) {
      throw _TaskPausedException();
    }
    if (task.status != ComicDownloadTaskStatus.running) {
      throw _TaskCanceledException();
    }
  }

  Never _throwByTaskStatus(String taskId) {
    final task = _taskById(taskId);
    if (task == null || task.status == ComicDownloadTaskStatus.canceled) {
      throw _TaskCanceledException();
    }
    if (task.status == ComicDownloadTaskStatus.paused) {
      throw _TaskPausedException();
    }
    throw _TaskCanceledException();
  }

  void _registerCancelToken(String taskId, CancelToken token) {
    final tokens = _taskCancelTokens.putIfAbsent(taskId, () => <CancelToken>[]);
    tokens.add(token);
  }

  void _unregisterCancelToken(String taskId, CancelToken token) {
    final tokens = _taskCancelTokens[taskId];
    if (tokens == null) return;
    tokens.remove(token);
    if (tokens.isEmpty) {
      _taskCancelTokens.remove(taskId);
    }
  }

  void _cancelTokensForTask(String taskId, {required String reason}) {
    final tokens = _taskCancelTokens[taskId];
    if (tokens == null) return;

    for (final token in List.of(tokens)) {
      if (!token.isCancelled) {
        token.cancel(reason);
      }
    }
  }

  ComicDownloadTask? _taskById(String taskId) {
    if (!ref.mounted) return null;
    return _firstTaskWhere((task) => task.taskId == taskId);
  }

  ComicDownloadTask? _firstTaskWhere(
    bool Function(ComicDownloadTask task) test,
  ) {
    for (final task in state) {
      if (test(task)) return task;
    }
    return null;
  }

  void _updateTask(
    String taskId,
    ComicDownloadTask Function(ComicDownloadTask old) updater,
  ) {
    bool changed = false;
    final updated = <ComicDownloadTask>[];

    for (final task in state) {
      if (task.taskId == taskId) {
        updated.add(updater(task));
        changed = true;
      } else {
        updated.add(task);
      }
    }

    if (!changed) return;
    state = updated;
    _persistSoon();
  }

  // 高频进度更新节流 400ms 写库；关键生命周期节点直接调 _persistNow 立即落盘。
  void _persistSoon() {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 400), () {
      unawaited(
        _persistNow().catchError((Object error, StackTrace stack) {
          AppLogger().error('保存漫画下载任务失败', error, stack);
        }),
      );
    });
  }

  Future<void> _persistNow() async {
    _persistTimer?.cancel();
    _persistTimer = null;
    if (ref.mounted) await _store.saveDownloads(state);
  }

  void _setupRetryTimer() {
    _retryTimer?.cancel();

    int? nextRetryAt;
    for (final task in state) {
      if (task.status != ComicDownloadTaskStatus.retryWaiting) continue;
      final retryAt = task.nextRetryAtMs;
      if (retryAt != null && (nextRetryAt == null || retryAt < nextRetryAt)) {
        nextRetryAt = retryAt;
      }
    }
    if (nextRetryAt == null) return;
    final waitMs = max(0, nextRetryAt - _nowMs);
    _retryTimer = Timer(Duration(milliseconds: waitMs), _schedule);
  }

  int get _nowMs => DateTime.now().millisecondsSinceEpoch;

  void _dispose() {
    _retryTimer?.cancel();
    _persistTimer?.cancel();

    for (final tokens in _taskCancelTokens.values) {
      for (final token in tokens) {
        if (!token.isCancelled) {
          token.cancel('dispose');
        }
      }
    }

    _taskCancelTokens.clear();
    _runningTaskIds.clear();
  }
}

class _ImageDownloadJob {
  const _ImageDownloadJob({
    required this.chapterId,
    required this.chapterName,
    required this.remotePath,
    required this.relativePath,
    required this.localPath,
    required this.imageRef,
  });

  final String chapterId;
  final String chapterName;
  final String remotePath;
  final String relativePath;
  final String localPath;
  final Map<String, dynamic> imageRef;
}

class _TaskPausedException implements Exception {}

class _TaskCanceledException implements Exception {}
