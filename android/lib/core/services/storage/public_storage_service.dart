// 公共相册媒体导出桥接：通过 MethodChannel 将本机或下载媒体安全写入系统 Pictures/Movies 目录。

import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:permission_handler/permission_handler.dart';
import 'package:torrid/core/services/debug/logging_service.dart';
import 'package:torrid/core/services/io/io_service.dart';
import 'package:torrid/core/utils/util.dart';

/// 导出至系统公共媒体库后的位置描述。
class SavedMedia {
  final Uri uri;
  final String location;

  const SavedMedia({required this.uri, required this.location});
}

/// 通过原生 `torrid/public_media` 通道导出图片与视频到系统公共目录（Android Q+ 走 MediaStore）。
class PublicStorageService {
  PublicStorageService._();

  static const _channel = MethodChannel('torrid/public_media');
  static const dirComic = 'comic';
  static const dirGallery = 'gallery';

  /// 将内存字节先落到应用临时目录，再交给原生侧安全复制到系统相册。
  static Future<SavedMedia?> saveBytes({
    required String subDir,
    required String fileName,
    required List<int> bytes,
    String? mimeType,
  }) async {
    if (bytes.isEmpty) throw const FormatException('媒体文件为空');
    return saveDownload(
      subDir: subDir,
      fileName: fileName,
      mimeType: mimeType,
      download: (target) async {
        await File(target).writeAsBytes(bytes, flush: true);
      },
    );
  }

  /// 提供隔离临时路径执行下载，完成后导出至系统公共目录并清理临时文件。
  static Future<SavedMedia?> saveDownload({
    required String subDir,
    required String fileName,
    required Future<void> Function(String target) download,
    String? mimeType,
  }) async {
    final root = await IoService.temporaryDirectory('media_export');
    final work = await root.createTemp('export-');
    try {
      final source = File(path.join(work.path, 'source'));
      await download(source.path);
      return await copyFile(
        subDir: subDir,
        sourceFilePath: source.path,
        fileName: fileName,
        mimeType: mimeType,
      );
    } finally {
      try {
        await work.delete(recursive: true);
      } catch (error) {
        AppLogger().warning('清理媒体导出暂存失败: $error');
      }
    }
  }

  /// 复制应用私有目录内的媒体文件到公共相册；Android Q 以下缺权限时自动请求一次存储权限。
  static Future<SavedMedia?> copyFile({
    required String subDir,
    required String sourceFilePath,
    String? fileName,
    String? mimeType,
  }) async {
    final name = fileName == null || fileName.isEmpty
        ? generateUniqueFileName(
            'img',
            path.extension(sourceFilePath).replaceFirst('.', '').toLowerCase(),
          )
        : fileName;
    final arguments = {
      'path': sourceFilePath,
      'subDir': subDir,
      'fileName': name,
      'mimeType': mimeType,
    };
    Future<Map<String, dynamic>?> save() =>
        _channel.invokeMapMethod<String, dynamic>('saveFile', arguments);

    Map<String, dynamic>? saved;
    try {
      saved = await save();
    } on PlatformException catch (error) {
      if (error.code != 'storage_permission_required') {
        throw StateError(error.message ?? '媒体导出失败');
      }
      if (!await Permission.storage.request().isGranted) return null;
      saved = await save();
    }
    if (saved == null) throw StateError('系统未确认媒体导出成功');
    return SavedMedia(
      uri: Uri.parse(saved['uri'] as String),
      location: saved['location'] as String,
    );
  }

  static final _invalidDirChars = RegExp(r'[<>:"/\\|?*]');

  static String _sanitize(String input) =>
      input.replaceAll(' ', '_').replaceAll(_invalidDirChars, '');

  /// 生成带日期、十六进制时间戳与随机后缀的防重名导出文件名。
  static String generateUniqueFileName(String baseName, String extension) {
    final ts = DateTime.now().millisecondsSinceEpoch.toRadixString(16);
    final rnd = Random().nextInt(0x10000).toRadixString(16).padLeft(4, '0');
    return '${_sanitize(baseName)}_${getTodayDateString()}_$ts$rnd.$extension';
  }
}
