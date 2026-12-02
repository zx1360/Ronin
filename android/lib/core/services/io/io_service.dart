// 应用本机文件系统服务：映射同步相对键到私有磁盘路径，提供路径穿越防护与同目录原子写入。

import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:torrid/core/services/debug/logging_service.dart';
import 'package:torrid/core/utils/util.dart';

/// 本机用户附件、离线数据与临时文件的路径解析和原子读写工具。
class IoService {
  static Future<Directory>? _supportDirFuture;
  static Future<Directory?>? _externalDirFuture;

  // 缓存系统目录解析 Future；失败时清空缓存以便后续调用重新尝试。
  static Future<Directory> _supportDir() =>
      _supportDirFuture ??= getApplicationSupportDirectory().catchError((
        Object error,
        StackTrace stack,
      ) {
        _supportDirFuture = null;
        Error.throwWithStackTrace(error, stack);
      });

  static Future<Directory?> _externalDir() =>
      _externalDirFuture ??= getExternalStorageDirectory().catchError((
        Object error,
        StackTrace stack,
      ) {
        _externalDirFuture = null;
        Error.throwWithStackTrace(error, stack);
      });

  // 跨端同步键前缀到 ApplicationSupport/media/ 下本机子目录的唯一白名单映射。
  static const _userDirectories = {
    'img_storage/booklet': 'booklet',
    'img_storage/essay': 'essay',
    'img_storage/chat': 'chat',
    'essay_drafts': 'essay_drafts',
    'preferences': 'preferences',
  };

  /// 校验相对路径不含非法字符或 `.`/`..` 段，并确认解析结果严格位于 [root] 内以防目录穿越。
  static String safePath(Directory root, String relativePath) {
    final parts = relativePath.split('/');
    if (relativePath.isEmpty ||
        relativePath.contains(RegExp(r'[\\:\x00]')) ||
        parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw FormatException('无效的相对路径: $relativePath');
    }
    final result = path.joinAll([root.path, ...parts]);
    if (!path.isWithin(root.path, result)) {
      throw FormatException('路径超出存储目录: $relativePath');
    }
    return result;
  }

  static Future<String> _userPath(String key) async {
    final relative = key.startsWith('/') ? key.substring(1) : key;
    for (final entry in _userDirectories.entries) {
      if (relative == entry.key || relative.startsWith('${entry.key}/')) {
        final root = Directory(path.join((await _supportDir()).path, 'media'));
        // 同步键保持服务端约定格式，实际落盘位置统一映射到私有 media 子目录。
        return safePath(root, relative.replaceFirst(entry.key, entry.value));
      }
    }
    throw FormatException('未知的用户文件目录: $key');
  }

  /// 解析并确保对应用户数据目录存在。
  static Future<Directory> userDirectory(String key) async =>
      Directory(await _userPath(key)).create(recursive: true);

  /// 将同步相对键映射为私有存储区内的文件句柄（不保证文件已存在）。
  static Future<File> userFile(String key) async => File(await _userPath(key));

  /// 解析并确保外部应用私有目录下的离线子目录存在（如漫画离线包）。
  static Future<Directory> offlineDirectory(String relativePath) async {
    final root = await _externalDir();
    if (root == null) throw const FileSystemException('离线存储不可用');
    return Directory(safePath(root, relativePath)).create(recursive: true);
  }

  /// 解析外部应用私有目录下的离线文件句柄。
  static Future<File> offlineFile(String relativePath) async {
    final root = await _externalDir();
    if (root == null) throw const FileSystemException('离线存储不可用');
    return File(safePath(root, relativePath));
  }

  /// 在系统临时目录下解析并确保命名子目录存在（如 `media_share`、`media_export`）。
  static Future<Directory> temporaryDirectory(String name) async => Directory(
    safePath(await getTemporaryDirectory(), name),
  ).create(recursive: true);

  /// 通过同级临时目录落盘、刷盘并 `rename` 替换目标文件，确保异常中断不留下半截文件；拒绝空内容。
  static Future<File> writeAtomically(File target, List<int> bytes) async {
    if (bytes.isEmpty) throw const FormatException('文件内容为空');
    await target.parent.create(recursive: true);
    final work = await target.parent.createTemp('.write-');
    try {
      final staged = await File(
        path.join(work.path, 'data'),
      ).writeAsBytes(bytes, flush: true);
      return await staged.rename(target.path);
    } finally {
      await _cleanWork(work);
    }
  }

  /// 为外部来源图片分配随机 UUID 键并原子导入至指定用户目录，返回同步相对键。
  static Future<String> importUserImage(String directory, File source) async {
    final extension = path.extension(source.path).toLowerCase();
    final key = '$directory/${generateId()}$extension';
    final target = await userFile(key);
    await target.parent.create(recursive: true);
    final work = await target.parent.createTemp('.write-');
    try {
      final staged = await source.copy(path.join(work.path, 'data'));
      if (await staged.length() == 0) {
        throw const FormatException('图片文件为空');
      }
      await staged.rename(target.path);
      return key;
    } finally {
      await _cleanWork(work);
    }
  }

  static Future<void> _cleanWork(Directory directory) async {
    try {
      await directory.delete(recursive: true);
    } catch (error) {
      AppLogger().warning('清理文件暂存失败: $error');
    }
  }

  /// 删除指定同步键对应的本机用户文件（不存在时静默忽略）。
  static Future<void> deleteUserFile(String key) async {
    final file = await userFile(key);
    if (await file.exists()) await file.delete();
  }

  /// 递归删除指定同步键对应的本机用户目录（不存在时静默忽略）。
  static Future<void> deleteUserDirectory(String key) async {
    final directory = Directory(await _userPath(key));
    if (await directory.exists()) await directory.delete(recursive: true);
  }

  /// 递归删除外部离线存储中的指定目录。
  static Future<void> deleteOfflineDirectory(String key) async {
    final root = await _externalDir();
    if (root == null) throw const FileSystemException('离线存储不可用');
    final directory = Directory(safePath(root, key));
    if (await directory.exists()) await directory.delete(recursive: true);
  }

  /// 按同步键读取已存在的本机图片；键为空、非法或读取失败时返回 `null` 供界面降级占位。
  static Future<File?> getImageFile(String key) async {
    if (key.isEmpty) return null;
    try {
      final file = await userFile(key);
      return await file.exists() ? file : null;
    } catch (error) {
      AppLogger().warning('读取用户图片失败: $error');
      return null;
    }
  }
}
