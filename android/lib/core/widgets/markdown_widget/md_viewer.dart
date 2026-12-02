// 通用 Markdown 只读查看器：支持整页滚动与嵌入式收缩布局，统一外链打开、网络图占位与复选框样式。

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'md_style_sheet.dart';

/// 通用只读 Markdown 视图；[shrinkWrap] 为 `true` 时切换为 `MarkdownBody`，供外部滚动容器嵌套使用。
///
/// 未提供 [onTapLink] 时默认使用系统外部浏览器打开合法链接。
class MdViewer extends StatelessWidget {
  final String data;
  final bool selectable;
  final bool shrinkWrap;
  final MarkdownStyleSheet? styleSheet;
  final EdgeInsets? padding;
  final void Function(String text, String? href, String title)? onTapLink;

  const MdViewer({
    super.key,
    required this.data,
    this.selectable = true,
    this.shrinkWrap = false,
    this.styleSheet,
    this.padding,
    this.onTapLink,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveStyleSheet = styleSheet ?? MdStyleSheet.fromContext(context);
    final effectivePadding = padding ?? const EdgeInsets.all(16);
    final tapLink = onTapLink ?? _defaultOnTapLink;

    if (shrinkWrap) {
      final body = MarkdownBody(
        data: data,
        selectable: selectable,
        styleSheet: effectiveStyleSheet,
        onTapLink: tapLink,
        imageBuilder: _buildImage,
        checkboxBuilder: _buildCheckbox,
      );
      return effectivePadding == EdgeInsets.zero
          ? body
          : Padding(padding: effectivePadding, child: body);
    }

    return Markdown(
      data: data,
      selectable: selectable,
      padding: effectivePadding,
      styleSheet: effectiveStyleSheet,
      onTapLink: tapLink,
      imageBuilder: _buildImage,
      checkboxBuilder: _buildCheckbox,
    );
  }

  Future<void> _defaultOnTapLink(
    String text,
    String? href,
    String title,
  ) async {
    if (href == null || href.isEmpty) return;
    final uri = Uri.tryParse(href);
    if (uri != null && await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  Widget _buildImage(Uri uri, String? title, String? alt) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.network(
          uri.toString(),
          fit: BoxFit.contain,
          loadingBuilder: (context, child, loadingProgress) {
            if (loadingProgress == null) return child;
            return Container(
              height: 150,
              alignment: Alignment.center,
              child: CircularProgressIndicator(
                value: loadingProgress.expectedTotalBytes != null
                    ? loadingProgress.cumulativeBytesLoaded /
                          loadingProgress.expectedTotalBytes!
                    : null,
              ),
            );
          },
          errorBuilder: (_, _, _) => Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.grey[200],
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.broken_image, color: Colors.grey[500]),
                const SizedBox(width: 8),
                Text(
                  alt ?? '图片加载失败',
                  style: TextStyle(color: Colors.grey[600]),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCheckbox(bool checked) {
    return Container(
      margin: const EdgeInsets.only(right: 8),
      child: Icon(
        checked ? Icons.check_box : Icons.check_box_outline_blank,
        size: 20,
        color: checked ? Colors.blue : Colors.grey,
      ),
    );
  }
}
