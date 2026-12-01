import 'dart:io';

import 'package:flutter/material.dart';
import 'package:torrid/core/services/io/io_service.dart';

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
    if (oldWidget.relativeImagePath != widget.relativeImagePath || _missing) {
      _loadFile();
    }
  }

  void _loadFile() {
    _missing = false;
    final future = IoService.getImageFile(widget.relativeImagePath);
    _fileFuture = future;
    future.then((file) {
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
