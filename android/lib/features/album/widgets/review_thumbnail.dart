// 复核与关联媒体列表使用的在线缩略图组件（按 mediaId 加载并限制解码尺寸）。

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/features/gallery/services/gallery_api_service.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

/// 仅凭媒体 ID 展示的在线缩略图：优先取 `preview` 并在失败时降级到 `thumb`，解码边长限 256px。
class ReviewThumbnail extends ConsumerWidget {
  const ReviewThumbnail({super.key, required this.id});

  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.watch(apiClientManagerProvider);
    const placeholder = Center(child: Icon(Icons.image_not_supported_outlined));
    if (api.baseUrl.isEmpty) return placeholder;

    Widget image(String type, ImageErrorWidgetBuilder onError) => Image(
      image: ResizeImage(
        CachedNetworkImageProvider(
          galleryMediaUrlById(api.baseUrl, id, type: type),
          headers: api.headers,
        ),
        width: 256,
        height: 256,
        policy: ResizeImagePolicy.fit,
      ),
      fit: BoxFit.contain,
      errorBuilder: onError,
    );

    return image(
      'preview',
      (_, _, _) => image('thumb', (_, _, _) => placeholder),
    );
  }
}
