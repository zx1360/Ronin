// 对话与近期回顾的 Drift 持久化仓储：读写本机会话、预设离线镜像与回顾历史。

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/services/storage/app_database.dart';
import 'package:torrid/features/chat/models/chat_models.dart';
import 'package:torrid/features/chat/models/review_models.dart';

/// 提供绑定到当前 [AppDatabase] 的 [ChatStore]。
final chatStoreProvider = Provider(
  (ref) => ChatStore(ref.watch(appDatabaseProvider)),
);

/// 对话会话、回顾预设镜像与回顾历史的本地数据库访问层。
///
/// 仅负责表记录读写；会话关联的本地图片文件由上层控制器清理。
class ChatStore {
  ChatStore(this.db);

  final AppDatabase db;

  /// 按最近更新时间倒序读取全部会话，时间戳转换为本地时区。
  Future<List<ChatConversation>> conversations() async => [
    for (final row in await (db.select(
      db.chatConversations,
    )..orderBy([(row) => OrderingTerm.desc(row.updatedAt)])).get())
      ChatConversation(
        id: row.id,
        title: row.title,
        createdAt: row.createdAt.toLocal(),
        updatedAt: row.updatedAt.toLocal(),
        messages: [
          for (final value in jsonDecode(row.messages) as List)
            ChatMessage.fromJson(value as Map<String, dynamic>),
        ],
      ),
  ];

  /// 幂等写入或更新单条会话（按主键冲突覆盖）。
  Future<void> save(ChatConversation conversation) => db
      .into(db.chatConversations)
      .insertOnConflictUpdate(
        ChatConversationRow(
          id: conversation.id,
          title: conversation.title,
          createdAt: conversation.createdAt,
          updatedAt: conversation.updatedAt,
          messages: jsonEncode(conversation.messages),
        ),
      );

  /// 事务内清除历史空会话并插入新会话，保证列表原子切换。
  Future<void> newConversation(
    ChatConversation conversation,
    List<String> emptyIds,
  ) => db.transaction(() async {
    await (db.delete(
      db.chatConversations,
    )..where((row) => row.id.isIn(emptyIds))).go();
    await save(conversation);
  });

  /// 删除指定会话记录（不含本机图片附件）。
  Future<void> deleteConversation(String id) =>
      (db.delete(db.chatConversations)..where((row) => row.id.equals(id))).go();

  /// 清空全部会话记录（不含本机图片附件）。
  Future<void> clearConversations() => db.delete(db.chatConversations).go();

  /// 按名称升序读取本地保存的回顾预设镜像。
  Future<List<ReviewPreset>> presets() async => [
    for (final row in await (db.select(
      db.reviewPresets,
    )..orderBy([(row) => OrderingTerm.asc(row.name)])).get())
      ReviewPreset(id: row.id, name: row.name, role: row.role, tone: row.tone),
  ];

  /// 在单批内用服务端返回的权威列表整体替换本地预设镜像。
  Future<void> replacePresets(List<ReviewPreset> presets) => db.batch((batch) {
    batch.deleteAll(db.reviewPresets);
    batch.insertAll(db.reviewPresets, [
      for (final item in presets)
        ReviewPresetRow(
          id: item.id,
          name: item.name,
          role: item.role,
          tone: item.tone,
        ),
    ]);
  });

  /// 持续监听回顾历史变化，按生成时间倒序输出。
  Stream<List<ReviewRecord>> watchHistory() =>
      (db.select(
        db.reviewHistory,
      )..orderBy([(row) => OrderingTerm.desc(row.createdAt)])).watch().map(
        (rows) => [
          for (final row in rows)
            ReviewRecord(
              id: row.id,
              presetName: row.presetName,
              span: row.span,
              createdAt: row.createdAt.toLocal(),
              content: row.content,
              stats: row.stats,
            ),
        ],
      );

  /// 新增一条已完成的回顾历史记录。
  Future<void> addReview(ReviewRecord record) => db
      .into(db.reviewHistory)
      .insert(
        ReviewHistoryRow(
          id: record.id,
          presetName: record.presetName,
          span: record.span,
          createdAt: record.createdAt,
          content: record.content,
          stats: record.stats,
        ),
      );

  /// 删除单条回顾历史记录。
  Future<void> removeReview(String id) =>
      (db.delete(db.reviewHistory)..where((row) => row.id.equals(id))).go();

  /// 清空本机全部回顾历史记录。
  Future<void> clearReviewHistory() => db.delete(db.reviewHistory).go();
}
