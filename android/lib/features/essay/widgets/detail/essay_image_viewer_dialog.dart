// 随笔详情页全屏图片查看器：通过 Dialog.fullscreen 与 PhotoView 实现本地图片缩放与拖拽浏览。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:photo_view/photo_view.dart';
import 'package:torrid/core/services/io/io_service.dart';

/// 以全屏 `Dialog.fullscreen` 弹窗展示本地相对路径 [path] 对应的大图，支持缩放与长图拖拽查看。
void showEssayImageViewer(BuildContext context, String path) {
  showDialog(
    context: context,
    barrierColor: Colors.black87,
    builder: (ctx) => _FullScreenImageViewer(relativePath: path),
  );
}

class _FullScreenImageViewer extends StatefulWidget {
  final String relativePath;

  const _FullScreenImageViewer({required this.relativePath});

  @override
  State<_FullScreenImageViewer> createState() => _FullScreenImageViewerState();
}

class _FullScreenImageViewerState extends State<_FullScreenImageViewer> {
  File? _imageFile;
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadImage();
  }

  Future<void> _loadImage() async {
    try {
      final file = await IoService.getImageFile(widget.relativePath);
      if (mounted) {
        setState(() {
          _imageFile = file;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = '图片加载失败';
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: Stack(
        children: [
          if (_isLoading)
            const Center(child: CircularProgressIndicator(color: Colors.white))
          else if (_error != null || _imageFile == null)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.error_outline,
                    color: Colors.white54,
                    size: 48,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    _error ?? '图片不存在',
                    style: const TextStyle(color: Colors.white54),
                  ),
                ],
              ),
            )
          else
            PhotoView(
              imageProvider: FileImage(_imageFile!),
              backgroundDecoration: const BoxDecoration(color: Colors.black),
              minScale: PhotoViewComputedScale.contained,
              maxScale: PhotoViewComputedScale.covered * 3,
              initialScale: PhotoViewComputedScale.contained,
              enableRotation: false,
              loadingBuilder: (context, event) => const Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),
              errorBuilder: (context, error, stackTrace) => const Center(
                child: Icon(
                  Icons.error_outline,
                  color: Colors.white54,
                  size: 48,
                ),
              ),
            ),

          Positioned(
            right: 16,
            top: MediaQuery.of(context).padding.top + 16,
            child: IconButton(
              icon: const Icon(Icons.close, color: Colors.white, size: 28),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ),
        ],
      ),
    );
  }
}
