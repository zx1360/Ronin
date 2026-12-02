// 时迹本地仓储与备份合并引擎：负责目录/会话事务写入、乐观锁校验、级联软删与手机端快照合并。

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/services/storage/app_database.dart';
import 'package:torrid/core/utils/util.dart';
import 'package:torrid/features/trace/trace_clock.dart';
import 'package:torrid/features/trace/trace_data.dart';
import 'package:torrid/features/trace/trace_scene.dart';

/// 提供绑定到当前本地数据库的 [TraceStore] 实例。
final traceStoreProvider = Provider(
  (ref) => TraceStore(ref.watch(appDatabaseProvider)),
);

/// 实时订阅时迹四表一致快照（排除已软删除会话），无监听者时自动释放。
final traceDataProvider = StreamProvider.autoDispose(
  (ref) => ref.watch(traceStoreProvider).watch(),
);

/// 时迹领域本地数据访问层。
///
/// 核心不变量：
/// - 同一场景在本地 `start` 事务内最多允许一条进行中会话（`endedMs == null && !deleted`）；
/// - 目录与会话更新均以单调递增 `version` 做乐观并发校验，防止旧视图覆写新状态；
/// - 软删场景/事项后经 [_applyCatalogDeletions] 级联更新关联会话，保证回顾与同步口径一致；
/// - 备份合并以手机端为主导，按不可逆状态优先级（`deletion` / `deleted` / `endedMs`）再按 `version` 决胜。
class TraceStore {
  TraceStore(this.db, {this.readClock = TraceClock.read});

  final AppDatabase db;
  final Future<TraceClock> Function() readClock;

  /// 订阅四表变更并在单事务内构建一致快照（不含已删除会话墓碑）。
  Stream<TraceData> watch() => db
      .customSelect(
        'SELECT 1',
        readsFrom: {
          db.traceScenes,
          db.traceItems,
          db.traceTags,
          db.traceSessions,
        },
      )
      .watch()
      .asyncMap((_) => db.transaction(() => _read(includeDeleted: false)));

  Future<TraceData> _read({required bool includeDeleted}) async => TraceData(
    await (db.select(
      db.traceScenes,
    )..orderBy([(s) => OrderingTerm.asc(s.id)])).get(),
    await (db.select(
      db.traceItems,
    )..orderBy([(i) => OrderingTerm.asc(i.name)])).get(),
    await (db.select(
      db.traceTags,
    )..orderBy([(t) => OrderingTerm.asc(t.name)])).get(),
    await (db.select(db.traceSessions)
          ..where(
            (s) =>
                includeDeleted ? const Constant(true) : s.deleted.equals(false),
          )
          ..orderBy([
            (s) => OrderingTerm.desc(s.startedMs),
            (s) => OrderingTerm.asc(s.id),
          ]))
        .get(),
  );

  SimpleSelectStatement<TraceSessions, TraceSession> _running() =>
      db.select(db.traceSessions)
        ..where((s) => s.endedMs.isNull() & s.deleted.equals(false));

  /// 查询按开始时间升序排列的进行中会话。
  ///
  /// [importedOnly] 为 `true` 时仅返回备份导入的缺锚点会话（`anchorDurationMs IS NULL`）
  /// 或所属场景已被软删的异常进行中会话。
  Future<List<TraceSession>> running({bool importedOnly = false}) {
    final query = _running()..orderBy([(s) => OrderingTerm.asc(s.startedMs)]);
    if (importedOnly) {
      final removed = db.selectOnly(db.traceScenes)
        ..addColumns([db.traceScenes.id])
        ..where(db.traceScenes.deletion.isNotNull());
      query.where(
        (s) => s.anchorDurationMs.isNull() | s.sceneId.isInQuery(removed),
      );
    }
    return query.get();
  }

  /// 按主键读取场景行（含已归档或已软删场景）。
  Future<TraceScene> sceneById(String id) =>
      (db.select(db.traceScenes)..where((s) => s.id.equals(id))).getSingle();

  /// 新建或更新场景；归档场景前在事务内校验该场景无进行中计时。
  Future<TraceScene> saveScene({
    TraceScene? scene,
    required String name,
    required String color,
    bool? archived,
  }) {
    final table = db.traceScenes;
    final canonicalColor = traceColorHex(color);
    if (canonicalColor == null) throw ArgumentError('请输入有效的六位颜色值');
    final row = TraceScene(
      id: scene?.id ?? generateId(),
      name: _name(name),
      color: canonicalColor,
      archived: archived ?? scene?.archived ?? false,
      version: _nextVersion(scene?.version),
    );
    Future<TraceScene> write() => _writeCatalog(
      table,
      row,
      scene == null
          ? null
          : table.id.equals(scene.id) &
                table.version.equals(scene.version) &
                table.deletion.isNull(),
    );
    if (archived != true) return write();
    return db.transaction(() async {
      await _ensureSceneIdle(row.id);
      return write();
    });
  }

  /// 按指定模式软删场景：`keep` 保留历史归入「其他」，`erase` 级联软删关联会话。
  Future<void> deleteScene(TraceScene scene, TraceDeletion mode) =>
      db.transaction(() async {
        await _ensureSceneIdle(scene.id);
        final table = db.traceScenes;
        await _writeCatalog(
          table,
          scene.copyWith(
            archived: true,
            deletion: Value(mode.name),
            version: _nextVersion(scene.version),
          ),
          table.id.equals(scene.id) &
              table.version.equals(scene.version) &
              table.deletion.isNull(),
        );
        if (mode == TraceDeletion.erase) await _applyCatalogDeletions();
      });

  Future<void> _ensureSceneIdle(String sceneId) async {
    if (await (_running()
              ..where((s) => s.sceneId.equals(sceneId))
              ..limit(1))
            .getSingleOrNull() !=
        null) {
      throw StateError('请先结束这个场景的计时');
    }
  }

  // 批量落库目录软删的会话级联效果：erase 抹除并标记墓碑，keep 解除事项引用；
  // 返回受影响行数，供 mergeBackup 判断是否因级联变更需要重新上传快照。
  Future<int> _applyCatalogDeletions() async {
    final version = _nextVersion(null);
    final erased = await db.customUpdate(
      """UPDATE trace_sessions SET deleted = 1, note = '', item_id = NULL,
          tag_ids_json = '[]', ended_ms = started_ms,
          boot_key = NULL, anchor_elapsed_ms = NULL, anchor_duration_ms = NULL,
          anchor_wall_ms = NULL, version = MAX(version + 1, ?)
        WHERE deleted = 0 AND (
          scene_id IN (SELECT id FROM trace_scenes WHERE deletion = 'erase') OR
          item_id IN (SELECT id FROM trace_items WHERE deletion = 'erase')
        )""",
      variables: [Variable<int>(version)],
      updates: {db.traceSessions},
      updateKind: UpdateKind.update,
    );
    final reassigned = await db.customUpdate(
      """UPDATE trace_sessions SET item_id = NULL, version = MAX(version + 1, ?)
        WHERE deleted = 0 AND
          item_id IN (SELECT id FROM trace_items WHERE deletion = 'keep')""",
      variables: [Variable<int>(version)],
      updates: {db.traceSessions},
      updateKind: UpdateKind.update,
    );
    return erased + reassigned;
  }

  /// 新建或更新场景下属事项；事务内校验所属场景未被软删。
  Future<TraceItem> saveItem(
    String sceneId,
    String name, {
    TraceItem? item,
    bool? archived,
  }) {
    final table = db.traceItems;
    final row = TraceItem(
      id: item?.id ?? generateId(),
      sceneId: item?.sceneId ?? sceneId,
      name: _name(name),
      archived: archived ?? item?.archived ?? false,
      version: _nextVersion(item?.version),
    );
    return db.transaction(() async {
      if ((await sceneById(row.sceneId)).deletion != null) {
        throw StateError('场景已删除');
      }
      return _writeCatalog(
        table,
        row,
        item == null
            ? null
            : table.id.equals(item.id) &
                  table.version.equals(item.version) &
                  table.deletion.isNull(),
      );
    });
  }

  /// 按指定模式软删事项，并级联清理关联会话（不允许删除正在计时中的事项）。
  Future<void> deleteItem(TraceItem item, TraceDeletion mode) =>
      db.transaction(() async {
        if (await (_running()
                  ..where((s) => s.itemId.equals(item.id))
                  ..limit(1))
                .getSingleOrNull() !=
            null) {
          throw StateError('请先结束这个事项的计时');
        }
        final table = db.traceItems;
        await _writeCatalog(
          table,
          item.copyWith(
            archived: true,
            deletion: Value(mode.name),
            version: _nextVersion(item.version),
          ),
          table.id.equals(item.id) &
              table.version.equals(item.version) &
              table.deletion.isNull(),
        );
        await _applyCatalogDeletions();
      });

  /// 新建或更新标签（标签仅支持归档与恢复，不支持删除）。
  Future<TraceTag> saveTag(String name, {TraceTag? tag, bool? archived}) {
    final table = db.traceTags;
    final row = TraceTag(
      id: tag?.id ?? generateId(),
      name: _name(name),
      archived: archived ?? tag?.archived ?? false,
      version: _nextVersion(tag?.version),
    );
    return _writeCatalog(
      table,
      row,
      tag == null
          ? null
          : table.id.equals(tag.id) & table.version.equals(tag.version),
    );
  }

  String _name(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw StateError('请输入名称');
    return trimmed;
  }

  Future<T> _writeCatalog<T extends Insertable<T>>(
    TableInfo<Table, T> table,
    T row,
    Expression<bool>? match,
  ) async {
    if (match == null) {
      await db.into(table).insert(row);
    } else if (await (db.update(table)..where((_) => match)).write(row) == 0) {
      throw StateError('分类已更新，请重新打开');
    }
    return row;
  }

  /// 为活跃场景开启一条新计时会话并写入本机单调时钟锚点。
  ///
  /// 支持补记较早的 [startedMs]（不得晚于当前墙钟），已过时长将记入初始 `anchorDurationMs`。
  Future<TraceSession> start(
    String sceneId, {
    TraceDetails details = emptyTraceDetails,
    int? startedMs,
  }) async {
    final clock = await readClock();
    final start = startedMs ?? clock.wallMs;
    final duration = _elapsedSinceStart(start, clock.wallMs);
    return db.transaction(() async {
      final available =
          await (db.select(db.traceScenes)..where(
                (s) =>
                    s.id.equals(sceneId) &
                    s.archived.equals(false) &
                    s.deletion.isNull(),
              ))
              .getSingleOrNull();
      if (available == null) throw StateError('场景已归档或删除');
      if (await (_running()
                ..where((s) => s.sceneId.equals(sceneId))
                ..limit(1))
              .getSingleOrNull() !=
          null) {
        throw StateError('这个场景已经在计时');
      }
      await _checkDetails(sceneId, details);
      return db
          .into(db.traceSessions)
          .insertReturning(
            TraceSessionsCompanion.insert(
              id: generateId(),
              sceneId: sceneId,
              startedMs: start,
              version: _nextVersion(null),
              itemId: Value(details.itemId),
              tagIdsJson: Value(_encodeTags(details.tagIds)),
              note: Value(details.note.trim()),
              bootKey: Value(clock.bootKey),
              anchorElapsedMs: Value(clock.elapsedMs),
              anchorDurationMs: Value(duration),
              anchorWallMs: Value(clock.wallMs),
            ),
          );
    });
  }

  /// 以当前原生时钟重新锚定进行中会话（用于跨开机恢复或导入后继续计时，不递增同步版本号）。
  Future<TraceSession> resume(TraceSession session, {int? durationMs}) async {
    final clock = await readClock();
    return _updateSession(session, (current) async {
      if ((await sceneById(current.sceneId)).deletion != null) {
        throw StateError('场景已删除，请结束或丢弃这次计时');
      }
      return _anchor(current, clock, durationMs ?? clock.durationMs(current));
    }, runningOnly: true);
  }

  /// 按当前时钟实时耗时结束进行中会话，并清空本机时钟锚点。
  Future<TraceSession> stop(TraceSession session) async {
    final clock = await readClock();
    return _updateSession(
      session,
      (current) =>
          _withEnd(current, current.startedMs + clock.durationMs(current)),
      runningOnly: true,
    );
  }

  /// 按用户指定的 [durationMs] 结束进行中会话（用于「修正后结束」与恢复确认）。
  Future<TraceSession> finish(TraceSession session, int durationMs) =>
      _updateSession(
        session,
        (current) => _withEnd(current, current.startedMs + durationMs),
        runningOnly: true,
      );

  /// 保存会话明细及起止时间修改；若修改了进行中会话的 `startedMs`，同步重设时钟锚点。
  Future<TraceSession> saveDetails(
    TraceSession session, {
    required TraceDetails details,
    int? startedMs,
    int? endedMs,
  }) => _updateSession(session, (current) async {
    await _checkDetails(current.sceneId, details, previous: current);
    var edited = current.copyWith(
      startedMs: startedMs,
      itemId: Value(details.itemId),
      tagIdsJson: _encodeTags(details.tagIds),
      note: details.note.trim(),
    );
    final end = endedMs ?? current.endedMs;
    if (edited.startedMs != current.startedMs) {
      final clock = await readClock();
      final duration = _elapsedSinceStart(edited.startedMs, clock.wallMs);
      if (end == null) edited = _anchor(edited, clock, duration);
    }
    return end == null
        ? edited.copyWith(version: _nextVersion(current.version))
        : _withEnd(edited, end);
  });

  /// 丢弃会话：写入 `deleted = true` 墓碑并清空明细与锚点，保留主键行供同步传播删除。
  Future<TraceSession> discard(TraceSession session) =>
      _updateSession(session, (current) {
        return _withEnd(current, current.endedMs ?? current.startedMs).copyWith(
          deleted: true,
          itemId: const Value(null),
          tagIdsJson: '[]',
          note: '',
        );
      });

  String _encodeTags(Set<String> tagIds) => jsonEncode(tagIds.toList()..sort());

  // 仅校验本次新选中的事项/标签是否仍处于未归档有效状态，允许保留历史记录原有已归档引用。
  Future<void> _checkDetails(
    String sceneId,
    TraceDetails details, {
    TraceSession? previous,
  }) async {
    final itemId = details.itemId;
    if (itemId != null &&
        itemId != previous?.itemId &&
        await (db.select(db.traceItems)..where(
                  (i) =>
                      i.id.equals(itemId) &
                      i.sceneId.equals(sceneId) &
                      i.archived.equals(false) &
                      i.deletion.isNull(),
                ))
                .getSingleOrNull() ==
            null) {
      throw StateError('所选事项已归档或不属于这个场景');
    }
    final added = details.tagIds.difference(
      previous == null ? {} : decodeTraceTags(previous.tagIdsJson),
    );
    if (added.isEmpty) return;
    final tags = await (db.select(
      db.traceTags,
    )..where((t) => t.id.isIn(added) & t.archived.equals(false))).get();
    if (tags.length != added.length) throw StateError('所选标签已归档，请重新选择');
  }

  int _elapsedSinceStart(int startedMs, int nowMs) {
    if (startedMs < 0) throw ArgumentError('开始时间无效');
    if (startedMs > nowMs) throw ArgumentError('开始时间不能晚于当前时间');
    return nowMs - startedMs;
  }

  TraceSession _anchor(
    TraceSession session,
    TraceClock clock,
    int durationMs,
  ) => session.copyWith(
    bootKey: Value(clock.bootKey),
    anchorElapsedMs: Value(clock.elapsedMs),
    anchorDurationMs: Value(durationMs),
    anchorWallMs: Value(clock.wallMs),
  );

  TraceSession _withEnd(TraceSession session, int endedMs) {
    if (endedMs < session.startedMs) throw ArgumentError('结束时间早于开始时间');
    return session
        .copyWith(
          endedMs: Value(endedMs),
          version: _nextVersion(session.version),
        )
        .withClockOf(null);
  }

  /// 读取单条未软删会话，不存在或已删除返回 `null`。
  Future<TraceSession?> sessionById(String id) => (db.select(
    db.traceSessions,
  )..where((s) => s.id.equals(id) & s.deleted.equals(false))).getSingleOrNull();

  Future<TraceSession> _updateSession(
    TraceSession expected,
    FutureOr<TraceSession> Function(TraceSession) update, {
    bool runningOnly = false,
  }) => db.transaction(() async {
    final current = await sessionById(expected.id);
    if (current == null) throw StateError('这条计时已移除');
    if (runningOnly && current.endedMs != null) throw StateError('这条计时已经结束');
    if (!runningOnly && current.version != expected.version) {
      throw StateError('记录已更新，请重新打开');
    }
    final updated = await update(current);
    await db.update(db.traceSessions).replace(updated);
    return updated;
  });

  /// 在单个事务中将远端快照 [remote] 与本机全量记录（含墓碑）合并。
  ///
  /// 合并规则：
  /// - 先比较单调状态优先级（场景/事项 `erase > keep > null`，会话 `deleted > ended > running`），
  ///   同优先级再比较 `version`；同优先级同版本但非时钟字段不一致时抛 [FormatException] 中止；
  /// - 仍在进行且 `startedMs` 未变的会话保留本机时钟锚点，避免同步冲掉单调计时基准；
  /// - 若合并结果领先远端或触发了目录删除级联，返回合并后的全量快照供回写，否则返回 `null`。
  Future<TraceData?> mergeBackup(TraceData remote) => db.transaction(() async {
    final local = await _read(includeDeleted: true);
    var upload = false;
    late final TraceData snapshot;
    await db.batch((batch) {
      List<T> merge<T extends Insertable<T>>(
        TableInfo<Table, T> table,
        List<T> kept,
        List<T> received,
        String Function(T) identity,
        int Function(T) version, {
        int Function(T)? priority,
        T Function(T?, T)? keepLocalFields,
      }) {
        final rows = {for (final row in kept) identity(row): row};
        final changes = <Insertable<T>>[];
        for (final incoming in received) {
          final id = identity(incoming);
          final previous = rows[id];
          final rank = previous == null || priority == null
              ? 0
              : priority(incoming) - priority(previous);
          if (previous == null ||
              rank > 0 ||
              (rank == 0 && version(incoming) > version(previous))) {
            final merged =
                keepLocalFields?.call(previous, incoming) ?? incoming;
            rows[id] = merged;
            // 备份携带完整行，显式传入 false 以写入 NULL 列覆盖旧值。
            changes.add(RawValuesInsertable<T>(merged.toColumns(false)));
          } else if (rank < 0 || version(incoming) < version(previous)) {
            upload = true;
          } else if (!_sameBackupRow(previous, incoming)) {
            throw const FormatException('时迹备份有同版本冲突，未覆盖本机记录');
          }
        }
        if (rows.length > received.length) upload = true;
        if (changes.isNotEmpty) batch.insertAllOnConflictUpdate(table, changes);
        return rows.values.toList();
      }

      for (final item in remote.items) {
        final previous = local.itemById[item.id];
        if (previous != null && previous.sceneId != item.sceneId) {
          throw const FormatException('事项所属场景冲突');
        }
      }
      snapshot = TraceData(
        merge(
          db.traceScenes,
          local.scenes,
          remote.scenes,
          (row) => row.id,
          (row) => row.version,
          priority: (row) => TraceDeletion.priority(row.deletion),
        ),
        merge(
          db.traceItems,
          local.items,
          remote.items,
          (row) => row.id,
          (row) => row.version,
          priority: (row) => TraceDeletion.priority(row.deletion),
        ),
        merge(
          db.traceTags,
          local.tags,
          remote.tags,
          (row) => row.id,
          (row) => row.version,
        ),
        merge(
          db.traceSessions,
          local.sessions,
          remote.sessions,
          (row) => row.id,
          (row) => row.version,
          priority: (row) => row.deleted
              ? 2
              : row.endedMs != null
              ? 1
              : 0,
          keepLocalFields: (previous, incoming) {
            if (previous == null) return incoming;
            if (previous.sceneId != incoming.sceneId) {
              throw const FormatException('备份中的计时场景与本机记录冲突');
            }
            return incoming.endedMs == null &&
                    !incoming.deleted &&
                    previous.startedMs == incoming.startedMs
                ? incoming.withClockOf(previous)
                : incoming;
          },
        ),
      );
    });
    if (await _applyCatalogDeletions() > 0) {
      return _read(includeDeleted: true);
    }
    return upload ? snapshot : null;
  });

  bool _sameBackupRow(Object a, Object b) {
    if (a is TraceSession && b is TraceSession) {
      return a.withClockOf(null) == b.withClockOf(null);
    }
    return a == b;
  }

  // 以微秒时间戳与旧版本 + 1 取大，兼顾跨设备时钟顺序与本机严格单调递增。
  int _nextVersion(int? previous) =>
      math.max(DateTime.now().microsecondsSinceEpoch, (previous ?? 0) + 1);
}
