// 本机缓存管理服务：维护缓存期限/容量偏好、统计与清理网络图片缓存及导出/分享临时目录。

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:torrid/core/services/debug/logging_service.dart';
import 'package:torrid/core/services/storage/prefs_service.dart';
import 'package:torrid/core/utils/util.dart';

/// 本机缓存淘汰策略配置，持久化于 `PrefsService` 对应键值。
class CacheConfig {
  /// 缓存过期天数（默认 7 天）。
  final int expireDays;

  /// 图片与临时缓存合计容量上限，单位 MB（默认 500 MB）。
  final int maxSizeMB;

  /// 是否在启动时执行自动清理。
  final bool autoCleanEnabled;

  const CacheConfig({
    this.expireDays = 7,
    this.maxSizeMB = 500,
    this.autoCleanEnabled = true,
  });

  factory CacheConfig.fromPrefs() {
    final prefs = PrefsService().prefs;
    return CacheConfig(
      expireDays: prefs.getInt('cache_expire_days') ?? 7,
      maxSizeMB: prefs.getInt('cache_max_size_mb') ?? 500,
      autoCleanEnabled: prefs.getBool('cache_auto_clean') ?? true,
    );
  }

  /// 校验参数为正后写入持久化偏好。
  Future<void> saveToPrefs() async {
    if (expireDays <= 0 || maxSizeMB <= 0) {
      throw const FormatException('缓存期限和容量必须大于零');
    }
    final prefs = PrefsService().prefs;
    await prefs.setInt('cache_expire_days', expireDays);
    await prefs.setInt('cache_max_size_mb', maxSizeMB);
    await prefs.setBool('cache_auto_clean', autoCleanEnabled);
  }

  CacheConfig copyWith({
    int? expireDays,
    int? maxSizeMB,
    bool? autoCleanEnabled,
  }) {
    return CacheConfig(
      expireDays: expireDays ?? this.expireDays,
      maxSizeMB: maxSizeMB ?? this.maxSizeMB,
      autoCleanEnabled: autoCleanEnabled ?? this.autoCleanEnabled,
    );
  }
}

/// 缓存磁盘占用统计快照（单位：字节）。
class CacheInfo {
  final int imageCacheSize;
  final int tempCacheSize;

  const CacheInfo({this.imageCacheSize = 0, this.tempCacheSize = 0});

  int get totalSize => imageCacheSize + tempCacheSize;
  String get formattedTotal => formatFileSize(totalSize);
  String get formattedImageCache => formatFileSize(imageCacheSize);
  String get formattedTempCache => formatFileSize(tempCacheSize);
}

/// 统计并清理 `DefaultCacheManager` 图片缓存与本应用临时分享/导出目录。
class CacheService {
  const CacheService();

  /// 仅纳入本应用自建的临时子目录，避免误删系统或其他插件的临时文件。
  static const temporaryNames = ['media_share', 'media_export'];

  /// 临时目录最短保留期，避免清掉正被外部应用读取的分享或导出文件。
  static const temporaryRetention = Duration(days: 1);

  /// 统计当前网络图片缓存与受管临时目录的磁盘占用。
  Future<CacheInfo> getCacheInfo() async => CacheInfo(
    imageCacheSize: await _directorySize(await _imageDirectory()),
    tempCacheSize: await _temporarySize(),
  );

  Future<Directory> _imageDirectory() async => Directory(
    path.join((await getTemporaryDirectory()).path, DefaultCacheManager.key),
  );

  Future<int> _directorySize(Directory directory) async {
    if (!await directory.exists()) return 0;
    var size = 0;
    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is File) {
        try {
          size += await entity.length();
        } on PathNotFoundException {
          // 忽略统计期间并发删除的临时文件。
          continue;
        }
      }
    }
    return size;
  }

  Future<int> _temporarySize() async {
    final root = await getTemporaryDirectory();
    var size = 0;
    for (final name in temporaryNames) {
      final directory = Directory(path.join(root.path, name));
      size += await _directorySize(directory);
    }
    return size;
  }

  /// 应用启动自动清理：先清理过期临时目录，再按过期时间与剩余容量预算以 LRU 顺序淘汰图片缓存。
  ///
  /// 清理异常仅记录告警日志，不阻断应用启动流程。
  Future<void> performStartupCleanup() async {
    final config = CacheConfig.fromPrefs();
    if (!config.autoCleanEnabled) return;
    try {
      await _cleanTemporary(Duration(days: config.expireDays));
      var imageSize = await _directorySize(await _imageDirectory());
      if (imageSize == 0) return;
      final manager = DefaultCacheManager();
      // 触发缓存仓库初始化与内部元数据对齐。
      await manager.store.getCacheSize();
      final budget = math.max(
        0,
        config.maxSizeMB * 1024 * 1024 - await _temporarySize(),
      );
      final cutoff = DateTime.now().subtract(Duration(days: config.expireDays));
      final entries = await manager.config.repo.getAllObjects();
      entries.sort(
        (first, second) => (first.touched ?? DateTime(1970)).compareTo(
          second.touched ?? DateTime(1970),
        ),
      );
      for (final entry in entries) {
        if (entry.touched?.isBefore(cutoff) != false || imageSize > budget) {
          final file = await manager.config.fileSystem.createFile(
            entry.relativePath,
          );
          final size = await file.exists() ? await file.length() : 0;
          await manager.removeFile(entry.key);
          if (await file.exists()) await file.delete();
          imageSize -= size;
        }
      }
    } catch (error) {
      AppLogger().warning('启动缓存清理失败: $error');
    }
  }

  // 仅清理超过 max(age, temporaryRetention) 的一级任务子目录，保护近期仍在使用的导出/分享任务。
  Future<void> _cleanTemporary(Duration age) async {
    final root = await getTemporaryDirectory();
    final cutoff = DateTime.now().subtract(
      age < temporaryRetention ? temporaryRetention : age,
    );
    for (final name in temporaryNames) {
      final directory = Directory(path.join(root.path, name));
      if (!await directory.exists()) continue;
      await for (final entry in directory.list(followLinks: false)) {
        if (entry is! Directory) continue;
        try {
          if ((await entry.stat()).modified.isBefore(cutoff)) {
            await entry.delete(recursive: true);
          }
        } on PathNotFoundException {
          continue;
        }
      }
    }
  }

  /// 清空图片缓存元数据并补删缓存目录下可能残存的孤立文件。
  Future<void> clearImageCache() async {
    await DefaultCacheManager().emptyCache();
    final directory = await _imageDirectory();
    if (!await directory.exists()) return;
    await for (final entry in directory.list(followLinks: false)) {
      await entry.delete(recursive: entry is Directory);
    }
  }

  /// 清理超过 [temporaryRetention] 的分享/导出临时目录。
  Future<void> clearTempCache() => _cleanTemporary(temporaryRetention);

  /// 依次清理图片缓存与过期临时目录。
  Future<void> clearAllCache() async {
    await clearImageCache();
    await clearTempCache();
  }
}
