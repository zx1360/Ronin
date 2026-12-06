// 同步附件两阶段安装器：先在同分区临时目录暂存下载图片，切换目录并写库失败时按逆序回滚。

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:torrid/core/services/debug/logging_service.dart';

/// 逐文件安装下载图片并与数据库提交绑定；任意一步失败时逆序恢复被覆盖或移入的文件。
class TransferFiles {
  TransferFiles._(this.target, this.work, this.staged);

  final Directory target;
  final Directory work;
  final Directory staged;
  bool _keepBackup = false;

  /// 在 [target] 的同级父目录下创建 `.sync-*` 工作目录，确保 `rename` 落在同一文件系统上原子生效。
  static Future<TransferFiles> create(Directory target) async {
    await target.parent.create(recursive: true);
    final work = await target.parent.createTemp('.sync-');
    final staged = await Directory(p.join(work.path, 'images')).create();
    return TransferFiles._(target, work, staged);
  }

  /// 将 [staged] 内图片移入 [target] 后执行 [writeData]；出错时按逆序还原所有移动操作。
  ///
  /// 若回滚自身也失败，则保留 `previous/` 备份目录并阻止 [dispose] 删除，以便人工恢复旧文件。
  Future<void> apply(Future<void> Function() writeData) async {
    final previous = Directory(p.join(work.path, 'previous'));
    final undo = <(File, File)>[];
    try {
      final downloads = await staged
          .list(recursive: true)
          .where((e) => e is File)
          .cast<File>()
          .toList();
      for (final source in downloads) {
        final relative = p.relative(source.path, from: staged.path);
        final dest = File(p.join(target.path, relative));
        await dest.parent.create(recursive: true);
        final type = await FileSystemEntity.type(dest.path, followLinks: false);
        if (type != FileSystemEntityType.notFound) {
          if (type != FileSystemEntityType.file) {
            throw FileSystemException('图片目标不是普通文件', dest.path);
          }
          final backup = File(p.join(previous.path, relative));
          await backup.parent.create(recursive: true);
          await dest.rename(backup.path);
          undo.add((backup, dest));
        }
        await source.rename(dest.path);
        undo.add((dest, source));
      }
      await writeData();
    } catch (error) {
      final failures = <Object>[];
      for (final (source, dest) in undo.reversed) {
        try {
          await dest.parent.create(recursive: true);
          await source.rename(dest.path);
        } catch (restoreError) {
          failures.add(restoreError);
        }
      }
      if (failures.isNotEmpty) {
        _keepBackup = true;
        throw FileSystemException(
          '恢复失败，旧文件保留在 ${previous.path}: $error; $failures',
        );
      }
      rethrow;
    }
  }

  /// 清理临时工作目录；当回滚失败触发备份保留标记时跳过删除。
  Future<void> dispose() async {
    if (_keepBackup) return;
    try {
      await work.delete(recursive: true);
    } catch (e) {
      AppLogger().warning('清理传输暂存目录失败: $e');
    }
  }
}
