// 捆绑分组主文件选择对话框（Gallery 网格批量捆绑与 Album 在线批量捆绑共用）。

import 'package:flutter/material.dart';
import 'package:torrid/core/utils/util.dart';
import 'package:torrid/features/gallery/models/media_asset.dart';

/// 选择捆绑分组的主文件对话框（Gallery 网格批量捆绑与 Album 批量捆绑共用）。
Future<({String leadId, List<String> memberIds})?> showBundleLeadDialog(
  BuildContext context,
  List<MediaAsset> assets, {
  required Widget Function(MediaAsset asset) thumbnailBuilder,
  String title = '选择主文件',
  String description = '其余所选文件会加入主文件。若其中已有捆绑组，组内成员会一并移入。',
  bool Function(MediaAsset asset)? canLead,
}) async {
  final leadId = await showDialog<String>(
    context: context,
    builder: (_) => _BundleLeadDialog(
      assets: assets,
      thumbnailBuilder: thumbnailBuilder,
      title: title,
      description: description,
      canLead: canLead,
    ),
  );
  if (leadId == null) return null;
  return (
    leadId: leadId,
    memberIds: [
      for (final asset in assets)
        if (asset.id != leadId) asset.id,
    ],
  );
}

class _BundleLeadDialog extends StatefulWidget {
  final List<MediaAsset> assets;
  final Widget Function(MediaAsset asset) thumbnailBuilder;
  final String title;
  final String description;
  final bool Function(MediaAsset asset)? canLead;

  const _BundleLeadDialog({
    required this.assets,
    required this.thumbnailBuilder,
    required this.title,
    required this.description,
    this.canLead,
  });

  @override
  State<_BundleLeadDialog> createState() => _BundleLeadDialogState();
}

class _BundleLeadDialogState extends State<_BundleLeadDialog> {
  bool _isEligible(MediaAsset asset) =>
      widget.canLead?.call(asset) ?? (!asset.isDeleted && asset.isGroupLead);

  late String? _leadId = widget.assets.where(_isEligible).firstOrNull?.id;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _leadId == null ? '所选媒体中没有可作为主文件的项。' : widget.description,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: widget.assets.length,
                itemBuilder: (context, index) {
                  final asset = widget.assets[index];
                  final selected = asset.id == _leadId;
                  final eligible = _isEligible(asset);
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    enabled: eligible,
                    selected: selected,
                    leading: SizedBox.square(
                      dimension: 40,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: widget.thumbnailBuilder(asset),
                      ),
                    ),
                    trailing: Icon(
                      selected
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 20,
                    ),
                    title: Text(
                      fileNameOf(asset.filePath),
                      style: const TextStyle(fontSize: 13),
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: eligible
                        ? null
                        : Text(asset.isDeleted ? '待删除' : '已是其他主文件的成员'),
                    onTap: eligible
                        ? () => setState(() => _leadId = asset.id)
                        : null,
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _leadId == null
              ? null
              : () => Navigator.pop(context, _leadId),
          child: const Text('捆绑'),
        ),
      ],
    );
  }
}
