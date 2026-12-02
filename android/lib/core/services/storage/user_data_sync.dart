// 随笔与积微跨端增量同步（v2）基础设施：批次强校验、单调版本号、游标/墓碑持久化与删除/附件判定。

import 'package:drift/drift.dart';
import 'package:torrid/core/services/storage/app_database.dart';

/// 随笔模块在 v2 同步协议中的集合名列表。
const essayCollections = ['labels', 'essays'];

/// 积微模块在 v2 同步协议中的集合名列表。
const bookletCollections = ['styles', 'records'];

final _uuid = RegExp(
  r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$',
  caseSensitive: false,
);

/// 生成严格单调递增的 UTC 毫秒时间戳：若时钟回拨或同毫秒连写则取 `previous + 1ms`，
/// 确保新写入或删除墓碑版本号严格晚于先前版本。
DateTime nextUserDataTime([DateTime? previous]) {
  final now = DateTime.now().millisecondsSinceEpoch;
  final floor = (previous?.millisecondsSinceEpoch ?? 0) + 1;
  return DateTime.fromMillisecondsSinceEpoch(
    now > floor ? now : floor,
    isUtc: true,
  );
}

DateTime _readVersion(Object? value) {
  final time = value is String ? DateTime.tryParse(value) : null;
  if (time == null) throw const FormatException('数据缺少有效的更新时间');
  return time.toUtc();
}

/// 经结构与版本校验的单个 v2 增量同步批次，按集合索引变化行与删除墓碑。
///
/// 要求 `sync_version == 2`、非负整数 `cursor`、合法且批内唯一的 UUID，以及可解析的 `updated_at`
/// （随笔额外校验可选的 `labels_updated_at`）；重复墓碑保留较晚时间戳。
class UserDataBatch {
  UserDataBatch(this.module, Map<String, dynamic> data)
    : cursor = _readCursor(data) {
    final collections = module == 'essay'
        ? essayCollections
        : bookletCollections;
    for (final collection in collections) {
      final values = data[collection];
      if (values is! List) throw FormatException('缺少数据集合 $collection');
      final entries = <String, Map<String, dynamic>>{};
      for (final raw in values) {
        if (raw is! Map<String, dynamic>) {
          throw const FormatException('无效的同步记录');
        }
        final id = raw['id'];
        if (id is! String || !_uuid.hasMatch(id) || entries.containsKey(id)) {
          throw const FormatException('数据 ID 无效或重复');
        }
        _readVersion(raw['updated_at']);
        if (collection == 'essays' && raw['labels_updated_at'] != null) {
          _readVersion(raw['labels_updated_at']);
        }
        entries[id] = raw;
      }
      _rows[collection] = entries;
    }
    final deleted = data['tombstones'];
    if (deleted is! List) throw const FormatException('缺少删除标记列表');
    for (final raw in deleted) {
      if (raw is! Map || !collections.contains(raw['collection'])) {
        throw const FormatException('无效的删除标记');
      }
      final id = raw['id'];
      if (id is! String || !_uuid.hasMatch(id)) {
        throw const FormatException('无效的删除标记 ID');
      }
      final stamps = _deletions.putIfAbsent(
        raw['collection'] as String,
        () => {},
      );
      final stamp = _readVersion(raw['updated_at']);
      if (stamps[id]?.isAfter(stamp) != true) stamps[id] = stamp;
    }
  }

  final String module;
  final int cursor;
  final _rows = <String, Map<String, Map<String, dynamic>>>{};
  final _deletions = <String, Map<String, DateTime>>{};

  /// 返回该集合在当前批次中按 ID 索引的全部行快照。
  Map<String, Map<String, dynamic>> rows(String collection) =>
      _rows[collection]!;

  /// 返回当前批次在该集合内涉及更新或删除的所有记录 ID 并集。
  Set<String> affectedIds(String collection) => {
    ...rows(collection).keys,
    ...?_deletions[collection]?.keys,
  };

  static int _readCursor(Map<String, dynamic> data) {
    if (data['sync_version'] != 2) {
      throw const FormatException('服务端不支持增量合并，请先更新后端');
    }
    final cursor = data['cursor'];
    if (cursor is! int || cursor < 0) {
      throw const FormatException('服务端返回了无效的同步游标');
    }
    return cursor;
  }
}

/// 封装 `sync_cursors` 与 `sync_deletions` 表操作；
/// 增量合并期间须由调用方与业务表写入置于同一数据库事务内，确保数据、墓碑与主机游标原子提交。
extension UserDataSyncState on AppDatabase {
  /// 读取指定远端主机与模块的已提交游标；首次同步返回 0（请求全量快照）。
  Future<int> syncCursor(String address, String module) async {
    final row =
        await (select(syncCursors)..where(
              (row) => row.address.equals(address) & row.module.equals(module),
            ))
            .getSingleOrNull();
    return row?.revision ?? 0;
  }

  /// 持久化主机游标；仅应在对应批次业务数据与墓碑成功落库的同一事务末尾调用。
  Future<void> saveSyncCursor(String address, String module, int revision) =>
      into(syncCursors).insertOnConflictUpdate(
        SyncCursor(address: address, module: module, revision: revision),
      );

  /// 导出指定模块全部本机删除墓碑（UTC ISO-8601），随上传同步提交给服务端合并。
  Future<List<Map<String, String>>> tombstones(String module) async => [
    for (final row in await (select(
      syncDeletions,
    )..where((row) => row.module.equals(module))).get())
      {
        'collection': row.collection,
        'id': row.id,
        'updated_at': row.updatedAt.toUtc().toIso8601String(),
      },
  ];

  /// 查询单条记录在本机的最新删除墓碑时间。
  Future<DateTime?> deletedAt(
    String module,
    String collection,
    String id,
  ) async {
    final row =
        await (select(syncDeletions)..where(
              (row) =>
                  row.module.equals(module) &
                  row.collection.equals(collection) &
                  row.id.equals(id),
            ))
            .getSingleOrNull();
    return row?.updatedAt;
  }

  /// 记录本机删除墓碑：以原记录时间与既有墓碑时间的较晚者为基线推进 1ms，确保删除覆盖旧版本。
  Future<void> deleteVersion(
    String module,
    String collection,
    String id,
    DateTime? previous,
  ) async {
    final deleted = await deletedAt(module, collection, id);
    final latest = previous == null || (deleted?.isAfter(previous) ?? false)
        ? deleted
        : previous;
    await into(syncDeletions).insertOnConflictUpdate(
      SyncDeletion(
        module: module,
        collection: collection,
        id: id,
        updatedAt: nextUserDataTime(latest),
      ),
    );
  }

  /// 合并本机与远端批次对 [collection] 受影响 ID 的墓碑，每条 ID 取较晚删除时间；
  /// `save: true` 时仅将比本机更新的远端墓碑批量落库（应处于合并事务内）。
  Future<Map<String, DateTime>> deletionVersions(
    UserDataBatch sync,
    String collection, {
    bool save = false,
  }) async {
    final ids = sync.affectedIds(collection);
    if (ids.isEmpty) return {};
    final versions = {
      for (final row
          in await (select(syncDeletions)..where(
                (row) =>
                    row.module.equals(sync.module) &
                    row.collection.equals(collection) &
                    row.id.isIn(ids),
              ))
              .get())
        row.id: row.updatedAt,
    };
    final newer = <SyncDeletion>[];
    for (final entry
        in (sync._deletions[collection] ?? const <String, DateTime>{})
            .entries) {
      if (versions[entry.key]?.compareTo(entry.value) case final int order
          when order >= 0) {
        continue;
      }
      versions[entry.key] = entry.value;
      newer.add(
        SyncDeletion(
          module: sync.module,
          collection: collection,
          id: entry.key,
          updatedAt: entry.value,
        ),
      );
    }
    if (save && newer.isNotEmpty) {
      await batch((b) => b.insertAllOnConflictUpdate(syncDeletions, newer));
    }
    return versions;
  }
}

/// 依据跨端契约判断行版本是否已被删除：删除时间大于等于记录时间时删除优先。
bool isDeleted(DateTime version, DateTime? deletion) =>
    deletion != null && !version.isAfter(deletion);

/// 按与行合并一致的口径（较新获胜、同时间远端优先、删除同时间优先）计算最终存活记录引用的附件路径，
/// 供同步落地前预取缺失图片。
Set<String> syncAttachmentPaths(
  Map<String, ({DateTime updatedAt, Iterable<String> paths})> local,
  Map<String, Map<String, dynamic>> remote,
  Map<String, DateTime> deletions,
  Iterable<String> Function(Map<String, dynamic>) readPaths,
) => {
  for (final entry in local.entries)
    if (!isDeleted(entry.value.updatedAt, deletions[entry.key]) &&
        (!remote.containsKey(entry.key) ||
            entry.value.updatedAt.isAfter(
              _readVersion(remote[entry.key]!['updated_at']),
            )))
      ...entry.value.paths,
  for (final entry in remote.entries)
    if (!isDeleted(
          _readVersion(entry.value['updated_at']),
          deletions[entry.key],
        ) &&
        local[entry.key]?.updatedAt.isAfter(
              _readVersion(entry.value['updated_at']),
            ) !=
            true)
      ...readPaths(entry.value),
};
