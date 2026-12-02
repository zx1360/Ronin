// 媒体元数据增量补丁模型，统一本地即时应用、离线写队列合并与 PATCH 请求体构造。

import 'package:torrid/features/gallery/models/media_asset.dart';

/// 媒体标注更新意图。
///
/// 仅记录本次要修改的字段，未设置字段不出现在请求体中（服务端保留原值）：
/// - [message] 为空串表示清空备注；
/// - [groupId] 与 [clearGroup] 互斥，分别表示绑定主文件与解绑（`toBody` 中 [groupId] 优先）；
/// - [editParams] 与 [clearEditParams] 互斥，分别表示写入与清除编辑参数 JSON。
class MediaPatchIntent {
  final bool? isDeleted;
  final String? message;
  final String? groupId;
  final bool clearGroup;
  final String? editParams;
  final bool clearEditParams;
  final bool markProcessed;

  const MediaPatchIntent({
    this.isDeleted,
    this.message,
    this.groupId,
    this.clearGroup = false,
    this.editParams,
    this.clearEditParams = false,
    this.markProcessed = false,
  });

  bool get isEmpty =>
      isDeleted == null &&
      message == null &&
      groupId == null &&
      !clearGroup &&
      editParams == null &&
      !clearEditParams &&
      !markProcessed;

  /// 将补丁即时应用到本机 [MediaAsset] 镜像。
  MediaAsset applyTo(MediaAsset asset) => asset.copyWith(
    isDeleted: isDeleted,
    message: message,
    clearMessage: message == '',
    groupId: groupId,
    clearGroupId: clearGroup,
    editParams: editParams,
    clearEditParams: clearEditParams,
  );

  /// 合并另一份意图（[other] 中显式给出的字段覆盖本对象并清除互斥标记）。
  MediaPatchIntent merge(MediaPatchIntent other) {
    var nextGroupId = groupId;
    var nextClearGroup = clearGroup;
    if (other.groupId != null) {
      nextGroupId = other.groupId;
      nextClearGroup = false;
    } else if (other.clearGroup) {
      nextGroupId = null;
      nextClearGroup = true;
    }

    var nextEditParams = editParams;
    var nextClearEdit = clearEditParams;
    if (other.editParams != null) {
      nextEditParams = other.editParams;
      nextClearEdit = false;
    } else if (other.clearEditParams) {
      nextEditParams = null;
      nextClearEdit = true;
    }

    return MediaPatchIntent(
      isDeleted: other.isDeleted ?? isDeleted,
      message: other.message ?? message,
      groupId: nextGroupId,
      clearGroup: nextClearGroup,
      editParams: nextEditParams,
      clearEditParams: nextClearEdit,
      markProcessed: markProcessed || other.markProcessed,
    );
  }

  /// 构造 `PATCH /API/gallery/media` 请求体。
  Map<String, dynamic> toBody(List<String> mediaIds) {
    final body = <String, dynamic>{'media_ids': mediaIds};
    if (isDeleted != null) body['is_deleted'] = isDeleted;
    if (message != null) body['message'] = message;
    if (groupId != null) {
      body['group_id'] = groupId;
    } else if (clearGroup) {
      body['group_id'] = null;
    }
    if (editParams != null) {
      body['edit_params'] = editParams;
    } else if (clearEditParams) {
      body['edit_params'] = null;
    }
    if (markProcessed) body['mark_processed'] = true;
    return body;
  }
}
