// 对话输入栏和消息气泡共用的附件缩略图。

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/app/theme/theme_book.dart';
import 'package:torrid/core/widgets/file_img_builder/file_img_builder.dart';
import 'package:torrid/features/chat/models/chat_models.dart';
import 'package:torrid/features/gallery/services/gallery_api_service.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

class ChatAttachmentThumb extends ConsumerWidget {
  const ChatAttachmentThumb({
    super.key,
    required this.attachment,
    this.composerPreview = false,
  });

  final ChatAttachment attachment;
  final bool composerPreview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final double size = composerPreview ? 64 : 96;
    final showGallery = composerPreview
        ? !attachment.isLocal
        : attachment.isMedia;
    final localFallback = composerPreview
        ? const ColoredBox(color: AppTheme.surfaceContainerHighest)
        : const _BrokenImage();

    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: size,
        height: size,
        child: showGallery
            ? _galleryImage(ref)
            : FileImageBuilder(
                relativeImagePath: attachment.imagePath ?? '',
                width: composerPreview ? 56 : size,
                height: composerPreview ? 56 : size,
                placeholder: localFallback,
                errorWidget: localFallback,
              ),
      ),
    );
  }

  Widget _galleryImage(WidgetRef ref) {
    final api = ref.read(apiClientManagerProvider);
    return CachedNetworkImage(
      imageUrl: galleryMediaUrlById(api.baseUrl, attachment.mediaId ?? ''),
      httpHeaders: api.headers,
      fit: BoxFit.cover,
      errorWidget: (_, __, ___) => composerPreview
          ? const ColoredBox(
              color: AppTheme.surfaceContainerHighest,
              child: Icon(Icons.image, color: AppTheme.onSurfaceVariant),
            )
          : const _BrokenImage(),
    );
  }
}

class _BrokenImage extends StatelessWidget {
  const _BrokenImage();

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppTheme.surfaceContainerHighest,
      child: const Icon(
        Icons.broken_image_outlined,
        size: 20,
        color: AppTheme.onSurfaceVariant,
      ),
    );
  }
}
