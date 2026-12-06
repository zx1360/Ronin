// 随笔详情的正文、配图与留言列表。详情页另行挂载追加留言输入和快捷改标签入口。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:torrid/app/theme/theme_book.dart';
import 'package:torrid/core/utils/formatters.dart';
import 'package:torrid/features/essay/models/essay.dart';
import 'package:torrid/features/essay/pages/write_page.dart';
import 'package:torrid/features/essay/providers/essay_data_provider.dart';
import 'package:torrid/features/essay/providers/essay_derived_providers.dart';
import 'package:torrid/features/essay/services/essay_draft_store.dart';
import 'package:torrid/features/essay/widgets/detail/essay_image_viewer_dialog.dart';
import 'package:torrid/core/modals/confirm_dialog.dart';
import 'package:torrid/core/modals/snack_bar.dart';
import 'package:torrid/core/utils/util.dart';
import 'package:torrid/core/widgets/file_img_builder/file_img_builder.dart';
import 'package:torrid/core/widgets/mood_selector/mood_selector.dart';

/// 展示随笔原文与本机图片附件，提供已有留言编辑和续写草稿入口。
class EssayContentWidget extends ConsumerWidget {
  final Essay essay;
  const EssayContentWidget({super.key, required this.essay});

  // 写入时携带原留言供存储层比对，失败后留在弹窗供重试。
  Future<void> _editMessage(BuildContext context, WidgetRef ref, int index) {
    final message = essay.messages[index];
    var text = message.content;
    var saving = false;
    String? error;
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => PopScope(
          canPop: !saving,
          child: AlertDialog(
            title: const Text('编辑留言'),
            scrollable: true,
            content: TextFormField(
              initialValue: message.content,
              minLines: 2,
              maxLines: 6,
              readOnly: saving,
              onChanged: (value) => text = value,
              decoration: InputDecoration(errorText: error, errorMaxLines: 3),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: saving
                    ? null
                    : () async {
                        setState(() {
                          saving = true;
                          error = null;
                        });
                        try {
                          await ref
                              .read(essayStoreProvider)
                              .editMessage(essay.id, index, message, text);
                          if (context.mounted) Navigator.pop(context);
                        } catch (e) {
                          if (context.mounted) {
                            setState(() {
                              error = '$e';
                              saving = false;
                            });
                          }
                        }
                      },
                child: const Text('保存'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);

    final idMap = ref.watch(essayLabelPathsProvider);
    // 标签目录缺少节点时，显示随笔仍引用的标签 ID。
    final labelNames = essay.labels.map((l) => idMap[l] ?? l);

    final isToday = isSameDay(essay.date, DateTime.now());

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 4,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(
                  formatCnDateTime(essay.date),
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: Colors.grey[600]),
                ),
                if (essay.mood != null) ...[
                  MoodDisplay(mood: essay.mood, iconSize: 18, showLabel: true),
                ],
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  essay.wordCountText,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: Colors.grey[600]),
                ),
                IconButton(
                  onPressed: () {
                    Clipboard.setData(
                      ClipboardData(
                        text: essay.title.trim().isEmpty
                            ? essay.content
                            : '${essay.title}\n\n${essay.content}',
                      ),
                    );
                  },
                  icon: Icon(Icons.copy),
                ),
              ],
            ),
          ],
        ),

        const SizedBox(height: 16),

        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Wrap(
                spacing: 8.0,
                runSpacing: 4.0,
                children: labelNames
                    .map(
                      (name) => Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8.0,
                          vertical: 4.0,
                        ),
                        decoration: BoxDecoration(
                          color: theme.primaryColor.withAlpha(26),
                          borderRadius: BorderRadius.circular(12.0),
                        ),
                        child: Text(
                          name,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.primaryColor,
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
            ),
            if (isToday)
              IconButton(
                onPressed: () async {
                  final confirmed = await showConfirmDialog(
                    context,
                    title: "确认删除",
                    content: "删除后随笔将无法恢复, 是否继续?",
                  );
                  if (!confirmed || !context.mounted) return;
                  await ref.read(essayStoreProvider).deleteEssay(essay);
                  if (context.mounted) context.pop();
                },
                icon: Icon(
                  const IconData(0xe649, fontFamily: "iconfont"),
                  color: AppTheme.outline,
                ),
                padding: EdgeInsets.zero,
                splashRadius: 16,
                tooltip: "删除随笔(当天可用)",
              ),
            IconButton(
              onPressed: () async {
                try {
                  // 优先恢复该随笔的草稿，正文和标签修改沿用同一编辑流程。
                  final draft = await ref
                      .read(essayDraftStoreProvider)
                      .forEssay(essay.id);
                  if (!context.mounted) return;
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          EssayWritePage(original: essay, draft: draft),
                    ),
                  );
                } catch (error) {
                  if (context.mounted) {
                    showSnackBar(context, '打开草稿失败：$error');
                  }
                }
              },
              icon: Icon(
                const IconData(0xe60c, fontFamily: "iconfont"),
                color: AppTheme.outline,
              ),
              padding: EdgeInsets.zero,
              splashRadius: 16,
              tooltip: '编辑随笔',
            ),
          ],
        ),
        const SizedBox(height: 20),

        if (essay.title.trim().isNotEmpty) ...[
          Text(essay.title, style: theme.textTheme.headlineSmall),
          const SizedBox(height: 16),
        ],

        Text(
          // 正文按原文排版，Markdown 标记随文本显示。
          essay.content,
          style: Theme.of(
            context,
          ).textTheme.bodyLarge?.copyWith(height: 1.8, letterSpacing: 0.3),
          textAlign: TextAlign.justify,
        ),

        const SizedBox(height: 24),

        // 图片路径独立于正文，缩略图与全屏查看器共用同一本机附件引用。
        if (essay.imgs.isNotEmpty)
          Column(
            children: [
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  crossAxisSpacing: 8.0,
                  mainAxisSpacing: 8.0,
                  childAspectRatio: 1.0,
                ),
                itemCount: essay.imgs.length,
                itemBuilder: (context, index) {
                  return GestureDetector(
                    onDoubleTap: () =>
                        showEssayImageViewer(context, essay.imgs[index]),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8.0),
                      child: FileImageBuilder(
                        relativeImagePath: essay.imgs[index],
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 24),
            ],
          ),

        Text(
          '留言',
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        const Divider(height: 24),

        if (essay.messages.isEmpty)
          Text(
            '暂无留言',
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: Colors.grey[500]),
          )
        else
          ListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: essay.messages.length,
            itemBuilder: (context, index) {
              final message = essay.messages[index];
              return Padding(
                padding: const EdgeInsets.only(bottom: 16.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            formatCnDateTime(message.timestamp),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: Colors.grey[500],
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '编辑留言',
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          onPressed: () => _editMessage(context, ref, index),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.all(12.0),
                      decoration: BoxDecoration(
                        color: Colors.grey[100],
                        borderRadius: BorderRadius.circular(8.0),
                      ),
                      child: Text(
                        message.content,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}
