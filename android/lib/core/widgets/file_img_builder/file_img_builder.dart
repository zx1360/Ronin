// 本机相对路径图片渲染组件：通过 IoService 异步解析用户媒体文件，支持附件补齐后重建自动重查。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:torrid/core/services/io/io_service.dart';

/// 按同步相对键加载本机图片，支持原尺寸（[isOriginScale]）或固定宽高布局及自定义加载/错误占位。
class FileImageBuilder extends StatefulWidget {
  final String relativeImagePath;
  final bool isOriginScale;
  final double size;
  final double? width;
  final double? height;
  final BoxFit fit;
  final Widget? placeholder;
  final Widget? errorWidget;

  const FileImageBuilder({
    super.key,
    required this.relativeImagePath,
    this.isOriginScale = false,
    this.size = 60,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.placeholder,
    this.errorWidget,
  });

  @override
  State<FileImageBuilder> createState() => _FileImageBuilderState();
}

class _FileImageBuilderState extends State<FileImageBuilder> {
  late Future<File?> _fileFuture;
  bool _missing = false;

  @override
  void initState() {
    super.initState();
    _loadFile();
  }

  @override
  void didUpdateWidget(covariant FileImageBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 路径未变但上次解析缺失时仍需重查，使后台补齐本机附件后父组件重建即可显示图片。
    if (oldWidget.relativeImagePath != widget.relativeImagePath || _missing) {
      _loadFile();
    }
  }

  void _loadFile() {
    _missing = false;
    final future = IoService.getImageFile(widget.relativeImagePath);
    _fileFuture = future;
    future.then((file) {
      // 仅更新当前活跃请求对应的缺失标记，防止过期异步结果覆盖新路径状态。
      if (identical(_fileFuture, future)) _missing = file == null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.width ?? (widget.isOriginScale ? null : widget.size);
    final h = widget.height ?? (widget.isOriginScale ? null : widget.size);

    Widget fallback({required bool loading}) {
      if (loading && widget.placeholder != null) return widget.placeholder!;
      if (!loading && widget.errorWidget != null) return widget.errorWidget!;
      return Container(
        width: w ?? widget.size,
        height: h ?? widget.size,
        color: Colors.yellow.shade200,
        child: loading
            ? const Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            : Icon(Icons.task, color: Colors.yellow.shade700),
      );
    }

    return FutureBuilder<File?>(
      future: _fileFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return fallback(loading: true);
        }
        final file = snapshot.data;
        if (file == null) return fallback(loading: false);
        return Image.file(
          file,
          width: w,
          height: h,
          fit: widget.fit,
          errorBuilder: (_, _, _) => fallback(loading: false),
        );
      },
    );
  }
}
