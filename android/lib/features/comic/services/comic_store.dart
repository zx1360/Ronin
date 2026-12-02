// 漫画本机持久化仓库：基于 AppDatabase 管理目录、章节、阅读偏好与下载任务表的事务读写。

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/services/storage/app_database.dart';
import 'package:torrid/features/comic/models/chapter_info.dart';
import 'package:torrid/features/comic/models/comic_download_task.dart';
import 'package:torrid/features/comic/models/comic_info.dart';
import 'package:torrid/features/comic/models/comic_preference.dart';

/// 提供绑定当前 [appDatabaseProvider] 的 [ComicStore] 实例。
final comicStoreProvider = Provider(
  (ref) => ComicStore(ref.watch(appDatabaseProvider)),
);

/// 漫画领域 Drift 数据访问层，封装目录/章节原子替换、进度局部更新及下载队列快照写入。
class ComicStore {
  ComicStore(this.db);

  final AppDatabase db;

  ComicInfo _comic(ComicRow row) => ComicInfo(
    id: row.id,
    comicName: row.name,
    coverImage: row.coverImage,
    chapterCount: row.chapterCount,
    imageCount: row.imageCount,
    isPublic: row.isPublic,
    readed: row.readed,
  );

  ComicRow _comicRow(ComicInfo comic) => ComicRow(
    id: comic.id,
    name: comic.comicName,
    coverImage: comic.coverImage,
    chapterCount: comic.chapterCount,
    imageCount: comic.imageCount,
    isPublic: comic.isPublic,
    readed: comic.readed,
  );

  ChapterInfo _chapter(ComicChapterRow row) => ChapterInfo(
    id: row.id,
    comicId: row.comicId,
    chapterIndex: row.chapterIndex,
    dirName: row.dirName,
    images: (jsonDecode(row.images) as List).cast<Map<String, dynamic>>(),
  );

  ComicChapterRow _chapterRow(ChapterInfo chapter) => ComicChapterRow(
    id: chapter.id,
    comicId: chapter.comicId,
    chapterIndex: chapter.chapterIndex,
    dirName: chapter.dirName,
    images: jsonEncode(chapter.images),
  );

  Future<List<ComicInfo>> comics() async =>
      (await db.select(db.comicCatalog).get()).map(_comic).toList();

  Stream<List<ComicInfo>> watchComics() => db
      .select(db.comicCatalog)
      .watch()
      .map((rows) => rows.map(_comic).toList());

  Future<ComicInfo?> comic(String id) async {
    final row = await (db.select(
      db.comicCatalog,
    )..where((row) => row.id.equals(id))).getSingleOrNull();
    return row == null ? null : _comic(row);
  }

  Future<List<ChapterInfo>> chapters() async =>
      (await db.select(db.comicChapters).get()).map(_chapter).toList();

  /// 按 `chapterIndex` 升序（同序号按 `id` 兜底）监听指定漫画的本地章节列表。
  Stream<List<ChapterInfo>> watchChapters(String comicId) =>
      (db.select(db.comicChapters)
            ..where((row) => row.comicId.equals(comicId))
            ..orderBy([
              (row) => OrderingTerm.asc(row.chapterIndex),
              (row) => OrderingTerm.asc(row.id),
            ]))
          .watch()
          .map((rows) => rows.map(_chapter).toList());

  SimpleSelectStatement<ComicProgress, ComicProgressRow> _progress(
    String comicId,
  ) => db.select(db.comicProgress)..where((row) => row.comicId.equals(comicId));

  Stream<ComicPreference> watchProgress(String comicId) =>
      _progress(comicId).watchSingleOrNull().map(
        (row) => ComicPreference(
          comicId: comicId,
          chapterIndex: row?.chapterIndex ?? 0,
          flipReading: row?.flipReading ?? false,
        ),
      );

  /// 事务内合并更新单部漫画的章节进度或阅读模式，未传入的字段保留原值。
  Future<void> updateProgress(
    String comicId, {
    int? chapterIndex,
    bool? flipReading,
  }) => db.transaction(() async {
    final old = await _progress(comicId).getSingleOrNull();
    await db
        .into(db.comicProgress)
        .insertOnConflictUpdate(
          ComicProgressRow(
            comicId: comicId,
            chapterIndex: chapterIndex ?? old?.chapterIndex ?? 0,
            flipReading: flipReading ?? old?.flipReading ?? false,
          ),
        );
  });

  /// 仅将服务端权威字段（公开性、已读标记与章节/页统计）回写到本地目录，不覆盖本地封面路径。
  Future<void> syncFields(ComicInfo server) =>
      (db.update(
        db.comicCatalog,
      )..where((row) => row.id.equals(server.id))).write(
        ComicCatalogCompanion(
          isPublic: server.isPublic == null
              ? const Value.absent()
              : Value(server.isPublic),
          readed: server.readed == null
              ? const Value.absent()
              : Value(server.readed),
          chapterCount: Value(server.chapterCount),
          imageCount: Value(server.imageCount),
        ),
      );

  /// 同批次原子保存单部漫画目录并对齐其章节集合（删除不再存在的旧章节后再 upsert）。
  Future<void> saveComic(ComicInfo comic, List<ChapterInfo> chapters) =>
      db.batch((batch) {
        batch.insert(
          db.comicCatalog,
          _comicRow(comic),
          onConflict: DoUpdate((_) => _comicRow(comic)),
        );
        batch.deleteWhere(
          db.comicChapters,
          (row) =>
              row.comicId.equals(comic.id) &
              row.id.isNotIn(chapters.map((chapter) => chapter.id)),
        );
        batch.insertAllOnConflictUpdate(
          db.comicChapters,
          chapters.map(_chapterRow),
        );
      });

  /// 全量重扫本地目录后同事务对齐目录、章节与进度：已移除漫画的进度与目录一并清理，保留仍有文件的漫画进度。
  Future<void> replaceCatalog(
    List<ComicInfo> comics,
    List<ChapterInfo> chapters,
  ) => db.transaction(() async {
    final kept = comics.map((comic) => comic.id).toSet();
    final removed = (await db.select(db.comicCatalog).get())
        .where((comic) => !kept.contains(comic.id))
        .map((comic) => comic.id);
    await db.batch((batch) {
      batch.deleteWhere(db.comicProgress, (row) => row.comicId.isIn(removed));
      batch.deleteWhere(db.comicCatalog, (row) => row.id.isIn(removed));
      batch.deleteWhere(
        db.comicChapters,
        (row) => row.id.isNotIn(chapters.map((chapter) => chapter.id)),
      );
      batch.insertAllOnConflictUpdate(db.comicCatalog, comics.map(_comicRow));
      batch.insertAllOnConflictUpdate(
        db.comicChapters,
        chapters.map(_chapterRow),
      );
    });
  });

  /// 同批次删除本地漫画及其阅读进度（对应章节由外键 `ON DELETE CASCADE` 自动级联删除）。
  Future<void> removeComic(String id) => db.batch((batch) {
    batch.deleteWhere(db.comicProgress, (row) => row.comicId.equals(id));
    batch.deleteWhere(db.comicCatalog, (row) => row.id.equals(id));
  });

  /// 按创建时间倒序读取已持久化的下载任务列表。
  Future<List<ComicDownloadTask>> downloads() async => [
    for (final row in await (db.select(
      db.comicDownloads,
    )..orderBy([(row) => OrderingTerm.desc(row.createdAtMs)])).get())
      ComicDownloadTask.fromJson(jsonDecode(row.task) as Map<String, dynamic>),
  ];

  /// 以当前内存队列快照原子替换 `comic_downloads` 表内容（以 `comicId` 为主键去重）。
  Future<void> saveDownloads(List<ComicDownloadTask> tasks) =>
      db.batch((batch) {
        batch.deleteWhere(
          db.comicDownloads,
          (row) => row.comicId.isNotIn(tasks.map((task) => task.comicId)),
        );
        batch.insertAllOnConflictUpdate(db.comicDownloads, [
          for (final task in tasks)
            ComicDownloadRow(
              comicId: task.comicId,
              createdAtMs: task.createdAtMs,
              task: jsonEncode(task),
            ),
        ]);
      });
}
