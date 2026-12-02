// 应用核心 SQLite 数据库定义与 Riverpod 持有者：汇总各业务域 Drift 表结构并管理 v1→v5 迁移。

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:torrid/core/services/storage/storage_types.dart';
import 'package:torrid/features/essay/models/label.dart';

part 'app_database.g.dart';

/// 应用级单例业务库（`ApplicationSupport/torrid.sqlite`），在 Provider 容器销毁时关闭连接。
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase(
    LazyDatabase(() async {
      final support = await getApplicationSupportDirectory();
      return NativeDatabase.createInBackground(
        File(p.join(support.path, 'torrid.sqlite')),
      );
    }),
  );
  ref.onDispose(() => unawaited(db.close()));
  return db;
});

/// Torrid 本机业务数据库，统一承载同步状态、随笔、积微、对话、漫画、画廊与时迹表。
@DriftDatabase(
  include: {
    'sync.drift',
    '../../../features/essay/services/essay.drift',
    '../../../features/booklet/storage/booklet.drift',
    '../../../features/chat/services/chat.drift',
    '../../../features/comic/services/comic.drift',
    '../../../features/gallery/services/gallery.drift',
    '../../../features/trace/trace.drift',
  },
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor);

  @override
  int get schemaVersion => 5;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) => transaction(() async {
      await migrator.createAll();
      // 预置固定 ID 的隐藏根标签；1ms UTC 种子时间戳确保任何后续同步或编辑都严格晚于初始记录。
      await into(essayLabels).insert(
        EssayLabel(
          id: Label.hiddenId,
          name: '隐藏',
          parentId: null,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(1, isUtc: true),
        ),
      );
    }),
    onUpgrade: (migrator, from, to) => transaction(() async {
      if (from < 2) {
        // v1→v2 引入时迹模块：直接按最新 schema 建表和部分索引，故跳过 v3–v5 的增量表结构变更。
        await migrator.createTable(traceScenes);
        await migrator.createTable(traceItems);
        await migrator.createTable(traceTags);
        await migrator.createTable(traceSessions);
        await migrator.createIndex(traceSessionsRunning);
      } else {
        if (from < 3) {
          // v2→v3：补齐计时会话墙钟锚点列，用于跨重启/校时期间估算已逝时长。
          await migrator.addColumn(traceSessions, traceSessions.anchorWallMs);
        }
        if (from < 4) {
          // v3→v4：重建 trace_scenes，新增软删策略列 deletion 并将 ARGB 整数颜色迁移为 #RRGGBB 文本。
          await migrator.alterTable(
            TableMigration(
              traceScenes,
              newColumns: [traceScenes.deletion],
              columnTransformer: {
                traceScenes.color: const CustomExpression<String>(
                  "printf('#%06X', color & 16777215)",
                ),
              },
            ),
          );
        }
        if (from < 5) {
          // v4→v5：为时迹事项表补齐软删策略列 deletion。
          await migrator.addColumn(traceItems, traceItems.deletion);
        }
      }
    }),
    // SQLite 外键校验为连接级开关且默认关闭，每次建连必须显式开启以保障引用完整性与级联删除。
    beforeOpen: (_) => customStatement('PRAGMA foreign_keys = ON'),
  );

  /// 触发懒加载建库与迁移并验证连接可用，供启动流程显式预热。
  Future<void> initialize() async {
    await customSelect('SELECT 1').getSingle();
  }
}
