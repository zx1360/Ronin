// 随笔本机草稿模型，包装待编辑随笔与编辑前快照（新建时 original 为空）。
import 'package:torrid/features/essay/models/essay.dart';

/// 仅留存于本机的随笔草稿；[original] 非空表示编辑已有随笔，用于退出时判断脏状态。
class EssayDraft {
  final Essay essay;
  final Essay? original;
  final DateTime updatedAt;

  const EssayDraft({
    required this.essay,
    this.original,
    required this.updatedAt,
  });

  bool get hasContent =>
      essay.title.trim().isNotEmpty ||
      essay.content.trim().isNotEmpty ||
      essay.imgs.isNotEmpty ||
      essay.labels.isNotEmpty ||
      essay.mood != null;
}
