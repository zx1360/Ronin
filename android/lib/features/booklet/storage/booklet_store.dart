// Booklet 本机 SQLite 持久化与跨端增量同步存储，负责事务写入、乐观锁校验与跨表一致性约束。
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:torrid/core/models/mood.dart';
import 'package:torrid/core/services/storage/app_database.dart';
import 'package:torrid/core/services/storage/user_data_sync.dart';
import 'package:torrid/core/utils/serialization.dart';
import 'package:torrid/core/utils/util.dart';
import 'package:torrid/features/booklet/models/record.dart';
import 'package:torrid/features/booklet/models/style.dart';
import 'package:torrid/features/booklet/models/task.dart';
import 'package:torrid/features/booklet/utils/checkin_stats.dart';

/// 封装 `booklet_styles` 与 `booklet_records` 表的查询、事务写入、增量同步与全量快照导出。
/// 样式统计字段不落盘，由 [stylesWithStats] 基于当前记录集实时重算。
class BookletStore {
  BookletStore(this.db);

  final AppDatabase db;

  SimpleSelectStatement<BookletRecords, BookletRecord> _records() =>
      db.select(db.bookletRecords)
        ..orderBy([(row) => OrderingTerm.desc(row.date)]);

  /// 监听原始样式列表（不含派生统计字段，由上层 provider 通过 [stylesWithStats] 补齐）。
  Stream<List<Style>> watchStyles() => db
      .select(db.bookletStyles)
      .watch()
      .map((rows) => rows.map(_style).toList());

  /// 按 `date` 降序监听全部打卡记录。
  Stream<List<Record>> watchRecords() =>
      _records().watch().map((rows) => rows.map(_record).toList());

  Future<List<Style>> styles() async =>
      (await db.select(db.bookletStyles).get()).map(_style).toList();

  Future<List<Record>> records() async =>
      (await _records().get()).map(_record).toList();

  // 数据库表不存派生统计，先置 0 再由 stylesWithStats 统一重算。
  Style _style(BookletStyle row) => Style(
    id: row.id,
    startDate: dateFromJson(row.startDate),
    tasks: [
      for (final task in jsonDecode(row.tasks) as List)
        Task.fromJson(task as Map<String, dynamic>),
    ],
    updatedAt: row.updatedAt,
    validCheckIn: 0,
    fullyDone: 0,
    longestStreak: 0,
    longestFullyStreak: 0,
  );

  Record _record(BookletRecord row) => Record(
    id: row.id,
    styleId: row.styleId,
    date: dateFromJson(row.date),
    message: row.message,
    taskCompletion: (jsonDecode(row.taskCompletion) as Map)
        .cast<String, bool>(),
    mood: const MoodTypeConverter().fromJson(row.mood),
    updatedAt: row.updatedAt,
  );

  BookletStyle _styleRow(Style style) => BookletStyle(
    id: style.id,
    startDate: dateToJson(style.startDate),
    tasks: jsonEncode(style.tasks),
    updatedAt: style.updatedAt!,
  );

  BookletRecord _recordRow(Record record) => BookletRecord(
    id: record.id,
    styleId: record.styleId,
    date: dateToJson(record.date),
    message: record.message,
    taskCompletion: jsonEncode(record.taskCompletion),
    mood: record.mood?.name,
    updatedAt: record.updatedAt!,
  );

  // 跨表结构不变量：记录的 taskCompletion 键集必须与所属样式 tasks 的 ID 集合严格一一对应。
  bool _matchesStyle(Record record, Style? style) =>
      style != null &&
      record.taskCompletion.length == style.tasks.length &&
      style.tasks.every((task) => record.taskCompletion.containsKey(task.id));

  /// 检查今日是否已存在新启用的样式或今日打卡记录，用于新建样式前确认是否替换当日数据。
  Future<bool> hasDataToday() async {
    final today = dateToJson(getTodayDate());
    return (await db
            .customSelect(
              'SELECT 1 FROM booklet_styles WHERE start_date = ? '
              'UNION ALL SELECT 1 FROM booklet_records WHERE date = ? LIMIT 1',
              variables: [Variable(today), Variable(today)],
            )
            .getSingleOrNull()) !=
        null;
  }

  /// 事务内保存或清空单日打卡记录：
  /// 1. 跨表校验所属样式存在且任务键集一致；
  /// 2. 按 `(styleId, date)` 比对 `id` 与微秒级 `updatedAt` 实现乐观锁，冲突时抛 [StateError]；
  /// 3. 留言、心情与任务勾选全为空时视为删除：写墓碑并移除旧行；
  /// 4. 非空写入时以旧版本或历史墓碑时间为基线单调推进 `updatedAt`。
  Future<void> putRecord({required String styleId, required Record record}) =>
      db.transaction(() async {
        final style = await (db.select(
          db.bookletStyles,
        )..where((row) => row.id.equals(styleId))).getSingleOrNull();
        if (record.styleId != styleId ||
            !_matchesStyle(record, style == null ? null : _style(style))) {
          throw StateError('打卡样式已变化，请重新打开');
        }
        final previous =
            await (_records()..where(
                  (row) =>
                      row.styleId.equals(styleId) &
                      row.date.equals(dateToJson(record.date)),
                ))
                .getSingleOrNull();
        if ((previous != null && previous.id != record.id) ||
            previous?.updatedAt.microsecondsSinceEpoch !=
                record.updatedAt?.microsecondsSinceEpoch) {
          throw StateError('当天打卡已变化，请重试');
        }
        final empty =
            record.message.isEmpty &&
            record.mood == null &&
            record.taskCompletion.values.every((flag) => !flag);
        if (empty) {
          if (previous == null) return;
          await db.deleteVersion(
            'booklet',
            'records',
            record.id,
            previous.updatedAt,
          );
          await (db.delete(
            db.bookletRecords,
          )..where((row) => row.id.equals(record.id))).go();
          return;
        }
        final version =
            previous?.updatedAt ??
            await db.deletedAt('booklet', 'records', record.id);
        await db
            .into(db.bookletRecords)
            .insertOnConflictUpdate(
              _recordRow(record.copyWith(updatedAt: nextUserDataTime(version))),
            );
      });

  /// 事务内创建新打卡样式（要求 1–5 个不重复的非空任务）。
  /// 若当日已有样式或打卡且 `replaceToday` 为 `false`，抛 [StateError] 防止静默覆盖；
  /// 替换时为被删记录与样式写墓碑，并将样式墓碑版本抬升至不早于其关联记录，避免跨端合并冲突。
  Future<void> createStyle({
    required Style style,
    required bool replaceToday,
  }) => db.transaction(() async {
    if (style.tasks.isEmpty ||
        style.tasks.length > 5 ||
        style.tasks.any((task) => task.title.trim().isEmpty) ||
        style.tasks.map((task) => task.id).toSet().length !=
            style.tasks.length) {
      throw const FormatException('样式需要 1–5 个不同的非空任务');
    }
    final today = dateToJson(getTodayDate());
    final removedStyles = await (db.select(
      db.bookletStyles,
    )..where((row) => row.startDate.equals(today))).get();
    final styleIds = removedStyles.map((row) => row.id).toList();
    final removedRecords =
        await (_records()..where(
              (row) => row.date.equals(today) | row.styleId.isIn(styleIds),
            ))
            .get();
    if (!replaceToday &&
        (removedStyles.isNotEmpty || removedRecords.isNotEmpty)) {
      throw StateError('今天的样式或打卡已变化，请重新确认');
    }
    final versions = {
      for (final item in removedStyles) item.id: item.updatedAt,
    };
    for (final item in removedRecords) {
      await db.deleteVersion('booklet', 'records', item.id, item.updatedAt);
      // 样式墓碑时间不得早于其下被删记录，保证远端合并时先/同步淘汰整组数据。
      if (versions[item.styleId]?.isBefore(item.updatedAt) == true) {
        versions[item.styleId] = item.updatedAt;
      }
    }
    for (final entry in versions.entries) {
      await db.deleteVersion('booklet', 'styles', entry.key, entry.value);
    }
    await (db.delete(
      db.bookletRecords,
    )..where((row) => row.id.isIn(removedRecords.map((item) => item.id)))).go();
    await (db.delete(
      db.bookletStyles,
    )..where((row) => row.id.isIn(styleIds))).go();
    await db
        .into(db.bookletStyles)
        .insert(_styleRow(style.copyWith(updatedAt: nextUserDataTime())));
  });

  /// 事务内比对本机样式与远端同步批次（含样式墓碑），计算需同步的任务配图路径集合。
  Future<Set<String>> syncImages(UserDataBatch sync) =>
      db.transaction(() async {
        return syncAttachmentPaths(
          {
            for (final style in await styles())
              style.id: (
                updatedAt: style.updatedAt!,
                paths: style.tasks.map((task) => task.image),
              ),
          },
          sync.rows('styles'),
          await db.deletionVersions(sync, 'styles'),
          (json) =>
              (json['tasks'] as List).map((task) => task['image'] as String),
        );
      });

  /// 单事务内合并远端增量数据、墓碑与主机同步游标：
  /// - 依据 `updatedAt`（LWW）与墓碑版本裁决本机/远端去留；
  /// - 若已有记录变更了 `(styleId, date)`，先删后写避免触发唯一索引冲突；
  /// - 批写后对受影响样式重查并校验所有关联记录的 [_matchesStyle]，不一致则回滚整个事务。
  Future<void> syncData(
    UserDataBatch sync, {
    required String address,
  }) => db.transaction(() async {
    final deletedRecords = await db.deletionVersions(
      sync,
      'records',
      save: true,
    );
    final deletedStyles = await db.deletionVersions(sync, 'styles', save: true);
    final oldStyles = {
      for (final row in await (db.select(
        db.bookletStyles,
      )..where((row) => row.id.isIn(sync.affectedIds('styles')))).get())
        row.id: row,
    };
    final oldRecords = {
      for (final row
          in await (_records()
                ..where((row) => row.id.isIn(sync.affectedIds('records'))))
              .get())
        row.id: row,
    };
    final stylesToRemove = [
      for (final row in oldStyles.values)
        if (isDeleted(row.updatedAt, deletedStyles[row.id])) row.id,
    ];
    final recordsToRemove = {
      for (final row in oldRecords.values)
        if (isDeleted(row.updatedAt, deletedRecords[row.id])) row.id,
    };
    final styleWrites = <BookletStyle>[];
    final recordWrites = <BookletRecord>[];
    for (final json in sync.rows('styles').values) {
      final incoming = Style.fromJson(json);
      if (!isDeleted(incoming.updatedAt!, deletedStyles[incoming.id]) &&
          oldStyles[incoming.id]?.updatedAt.isAfter(incoming.updatedAt!) !=
              true) {
        styleWrites.add(_styleRow(incoming));
      }
    }
    for (final json in sync.rows('records').values) {
      final incoming = Record.fromJson(json);
      final old = oldRecords[incoming.id];
      if (isDeleted(incoming.updatedAt!, deletedRecords[incoming.id]) ||
          old?.updatedAt.isAfter(incoming.updatedAt!) == true) {
        continue;
      }
      final row = _recordRow(incoming);
      // 记录迁移到其他样式或日期时先删除旧行，防止同批写入触发 UNIQUE (style_id, date) 冲突。
      if (old != null && (old.styleId != row.styleId || old.date != row.date)) {
        recordsToRemove.add(row.id);
      }
      recordWrites.add(row);
    }
    final relatedStyles = {
      ...styleWrites.map((row) => row.id),
      ...recordWrites.map((row) => row.styleId),
      ...stylesToRemove,
    };
    await db.batch((batch) {
      batch.deleteWhere(
        db.bookletRecords,
        (row) => row.id.isIn(recordsToRemove),
      );
      batch.deleteWhere(db.bookletStyles, (row) => row.id.isIn(stylesToRemove));
      batch.insertAllOnConflictUpdate(db.bookletStyles, styleWrites);
      batch.insertAllOnConflictUpdate(db.bookletRecords, recordWrites);
    });
    if (relatedStyles.isNotEmpty) {
      final existing = {
        for (final row in await (db.select(
          db.bookletStyles,
        )..where((row) => row.id.isIn(relatedStyles))).get())
          row.id: _style(row),
      };
      for (final row
          in await (_records()..where((row) => row.styleId.isIn(relatedStyles)))
              .get()) {
        if (!_matchesStyle(_record(row), existing[row.styleId])) {
          throw const FormatException('打卡记录与样式不一致，请重试同步');
        }
      }
    }
    await db.saveSyncCursor(address, 'booklet', sync.cursor);
  });

  /// 事务内导出 `sync_version: 2` 全量快照（样式附带重算后的统计字段）及全部任务配图路径。
  Future<({Map<String, dynamic> data, Iterable<String> images})> snapshot() =>
      db.transaction(() async {
        final allRecords = await records();
        final allStyles = stylesWithStats(await styles(), allRecords);
        return (
          data: {
            'sync_version': 2,
            'styles': allStyles.map((style) => style.toJson()).toList(),
            'records': allRecords.map((record) => record.toJson()).toList(),
            'tombstones': await db.tombstones('booklet'),
          },
          images: allStyles.expand(
            (style) => style.tasks.map((task) => task.image),
          ),
        );
      });
}

/// 按 `styleId` 分组记录并为每个 [Style] 实时重算有效打卡、全完成与最长连续天数。
List<Style> stylesWithStats(Iterable<Style> styles, Iterable<Record> records) {
  final grouped = <String, List<Record>>{};
  for (final record in records) {
    (grouped[record.styleId] ??= []).add(record);
  }
  return [
    for (final style in styles)
      style.copyWith(
        validCheckIn: grouped[style.id]?.length ?? 0,
        fullyDone: countFullyDone(grouped[style.id] ?? const []),
        longestStreak: longestStreak(grouped[style.id] ?? const []),
        longestFullyStreak: longestFullyStreak(grouped[style.id] ?? const []),
      ),
  ];
}
