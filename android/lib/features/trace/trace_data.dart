// 时迹内存只读快照视图与远端备份 JSON 编解码（含引用完整性校验与本机时钟锚点剥离）。

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:torrid/core/services/storage/app_database.dart';
import 'package:torrid/features/trace/trace_scene.dart';

/// 单次计时会话可编辑的附加明细（事项、标签集合与留言）。
typedef TraceDetails = ({String? itemId, Set<String> tagIds, String note});

/// 空会话明细默认值，用于一键快速开始计时。
const emptyTraceDetails = (itemId: null, tagIds: <String>{}, note: '');

/// 时迹全量数据快照：派生索引、目录可见性过滤、回顾归类映射与累计时长汇总。
class TraceData {
  TraceData(this.scenes, this.items, this.tags, this.sessions);

  /// 承接「软删保留记录（`keep`）」场景历史会话的虚拟「其他」场景。
  static const otherScene = TraceScene(
    id: traceOtherSceneId,
    name: traceOtherSceneName,
    color: traceDefaultColor,
    archived: false,
    version: 0,
  );

  final List<TraceScene> scenes;
  final List<TraceItem> items;
  final List<TraceTag> tags;
  final List<TraceSession> sessions;

  late final sceneById = {for (final scene in scenes) scene.id: scene};
  late final itemById = {for (final item in items) item.id: item};
  late final tagById = {for (final tag in tags) tag.id: tag};
  late final _touchedScenes = {
    ...items.map((item) => item.sceneId),
    for (final session in sessions)
      if (!session.deleted) session.sceneId,
  };

  /// 在目录与计时页可见的场景列表：排除已删除场景以及从未被编辑或使用过的预设场景。
  late final catalogScenes = scenes
      .where(
        (scene) =>
            scene.deletion == null &&
            (scene.version != 0 ||
                !isTraceLegacyPreset(scene.id) ||
                _touchedScenes.contains(scene.id)),
      )
      .toList();

  /// 返回会话在回顾页中的归属场景。
  ///
  /// 数据库始终保留原始 `sceneId` 外键不改写，由场景的 `deletion == keep` 统一决定归入 [otherScene]。
  TraceScene historySceneFor(String sceneId) {
    final scene = sceneById[sceneId]!;
    return scene.deletion == TraceDeletion.keep.name ? otherScene : scene;
  }

  /// 按 ID 查询回顾场景，支持传入虚拟 ID [traceOtherSceneId]。
  TraceScene? historySceneById(String? sceneId) =>
      sceneId == traceOtherSceneId ? otherScene : sceneById[sceneId];

  /// 回顾筛选器可选场景列表：包含目录场景，以及存在 `keep` 历史记录时追加的 [otherScene]。
  late final historyScenes = [
    ...catalogScenes,
    if (history.any(
      (row) => historySceneFor(row.sceneId).id == traceOtherSceneId,
    ))
      otherScene,
  ];

  late final _historicalItems = {for (final row in history) row.itemId};

  /// 回顾筛选器在给定 [sceneId] 下可选的事项集合；对已 `keep` 删除场景仅保留历史引用过的事项。
  Iterable<TraceItem> historyItemsIn(String? sceneId) => items.where((item) {
    final deletion = sceneById[item.sceneId]?.deletion;
    if (item.deletion != null ||
        deletion == TraceDeletion.erase.name ||
        (deletion != null && !_historicalItems.contains(item.id))) {
      return false;
    }
    return sceneId == null || historySceneFor(item.sceneId).id == sceneId;
  });
  final _tagsBySession = <String, Set<String>>{};

  /// 解析并按会话 ID 缓存标签集合，避免列表渲染期间重复 `jsonDecode`。
  Set<String> tagsFor(TraceSession session) => _tagsBySession.putIfAbsent(
    session.id,
    () => decodeTraceTags(session.tagIdsJson),
  );

  /// 未结束且未删除的进行中会话。
  late final active = sessions
      .where((s) => s.endedMs == null && !s.deleted)
      .toList();

  /// 已结束且未删除的历史会话。
  late final history = sessions
      .where((s) => s.endedMs != null && !s.deleted)
      .toList();

  /// 全量历史总时长及按回顾场景聚合的时长映射。
  late final totals = _totals();

  ({int all, Map<String, int> scenes}) _totals() {
    var all = 0;
    final scenes = <String, int>{};
    for (final session in history) {
      final duration = session.endedMs! - session.startedMs;
      scenes.update(
        historySceneFor(session.sceneId).id,
        (ms) => ms + duration,
        ifAbsent: () => duration,
      );
      all += duration;
    }
    return (all: all, scenes: scenes);
  }

  /// 返回指定场景下未删除的事项列表（含已归档事项）。
  List<TraceItem> itemsIn(String sceneId) => items
      .where((item) => item.sceneId == sceneId && item.deletion == null)
      .toList();

  /// 反序列化并校验远端备份快照（仅接受 `format_version == 1`）。
  ///
  /// 校验主键唯一性、颜色合法性、外键归属、起止时间顺序，并强制剥离任何时钟锚点字段。
  factory TraceData.fromJson(Map<String, dynamic> json) {
    if (json['format_version'] != 1) {
      throw const FormatException('时迹备份版本不兼容');
    }
    List<T> rows<T>(String key, T Function(Map<String, dynamic>) parse) =>
        (json[key] as List)
            .map((row) => parse(row as Map<String, dynamic>))
            .toList();
    final data = TraceData(
      rows('scenes', (row) {
        // 兼容历史快照中以整型 ARGB/RGB 存储的场景色值，统一规范为 #RRGGBB。
        final color = switch (row['color']) {
          int value when value >= 0 && value <= 0xffffffff => traceColorFromRgb(
            value,
          ),
          String value => traceColorHex(value),
          _ => null,
        };
        if (color == null) throw const FormatException('时迹备份包含无效的场景颜色');
        return TraceScene.fromJson({...row, 'color': color});
      }),
      rows('items', TraceItem.fromJson),
      rows('tags', TraceTag.fromJson),
      rows('sessions', (row) {
        if (!row.containsKey('ended_ms')) throw const FormatException('缺少结束时间');
        return TraceSession.fromJson(_withoutClock(row));
      }),
    );
    if (data.sceneById.length != data.scenes.length ||
        data.itemById.length != data.items.length ||
        data.tagById.length != data.tags.length ||
        data.sessions.map((s) => s.id).toSet().length != data.sessions.length ||
        data.scenes.any(
          (s) =>
              s.id.isEmpty ||
              s.id == traceOtherSceneId ||
              s.name.trim().isEmpty ||
              s.version < 0 ||
              (s.deletion != null && TraceDeletion.priority(s.deletion) == 0),
        ) ||
        data.items.any(
          (i) =>
              i.id.isEmpty ||
              i.name.trim().isEmpty ||
              i.version < 0 ||
              (i.deletion != null && TraceDeletion.priority(i.deletion) == 0) ||
              !data.sceneById.containsKey(i.sceneId),
        ) ||
        data.tags.any(
          (t) => t.id.isEmpty || t.name.trim().isEmpty || t.version < 0,
        )) {
      throw const FormatException('时迹备份包含无效分类');
    }
    for (final session in data.sessions) {
      if (session.id.isEmpty ||
          session.version < 0 ||
          session.startedMs < 0 ||
          (session.endedMs != null && session.endedMs! < session.startedMs) ||
          !data.sceneById.containsKey(session.sceneId) ||
          (session.itemId != null &&
              data.itemById[session.itemId]?.sceneId != session.sceneId) ||
          data.tagsFor(session).any((id) => !data.tagById.containsKey(id))) {
        throw const FormatException('时迹备份包含无效计时记录');
      }
    }
    return data;
  }

  /// 导出供服务端存储的快照 JSON，自动剔除仅本机有效的时钟锚点字段。
  Map<String, dynamic> toJson() => {
    'format_version': 1,
    'scenes': scenes.map((row) => row.toJson()).toList(),
    'items': items.map((row) => row.toJson()).toList(),
    'tags': tags.map((row) => row.toJson()).toList(),
    'sessions': sessions.map((row) => _withoutClock(row.toJson())).toList(),
  };

  static Map<String, dynamic> _withoutClock(Map<String, dynamic> row) =>
      {...row}
        ..remove('boot_key')
        ..remove('anchor_elapsed_ms')
        ..remove('anchor_duration_ms')
        ..remove('anchor_wall_ms');
}

/// 会话本机时钟锚点复制/清空辅助扩展。
extension TraceSessionClock on TraceSession {
  /// 将 [source] 的四项时钟锚点字段复制到当前会话；传入 `null` 表示全部清空。
  TraceSession withClockOf(TraceSession? source) => copyWith(
    bootKey: Value(source?.bootKey),
    anchorElapsedMs: Value(source?.anchorElapsedMs),
    anchorDurationMs: Value(source?.anchorDurationMs),
    anchorWallMs: Value(source?.anchorWallMs),
  );
}

/// 解析 `trace_sessions.tag_ids_json` 列为标签 ID 集合。
Set<String> decodeTraceTags(String value) =>
    (jsonDecode(value) as List).cast<String>().toSet();
