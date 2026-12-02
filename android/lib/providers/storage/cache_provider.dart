// 缓存统计与清理状态管理 Provider：驱动设置页的缓存容量展示、自动清理配置持久化与防重入清理操作。

import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/core/services/storage/cache_service.dart';

part 'cache_provider.g.dart';

/// 缓存管理页状态快照，汇总磁盘占用统计、淘汰策略配置及加载/清理互斥标记。
class CacheState {
  final CacheInfo info;
  final CacheConfig config;
  final bool isLoading;
  final bool isClearing;
  final String? message;

  const CacheState({
    this.info = const CacheInfo(),
    this.config = const CacheConfig(),
    this.isLoading = false,
    this.isClearing = false,
    this.message,
  });

  CacheState copyWith({
    CacheInfo? info,
    CacheConfig? config,
    bool? isLoading,
    bool? isClearing,
    String? message,
    bool clearMessage = false,
  }) {
    return CacheState(
      info: info ?? this.info,
      config: config ?? this.config,
      isLoading: isLoading ?? this.isLoading,
      isClearing: isClearing ?? this.isClearing,
      message: clearMessage ? null : (message ?? this.message),
    );
  }
}

/// 常驻缓存状态管理器：通过 `isClearing` 防止并发清理，并在每次清理完成后自动重算磁盘占用。
@Riverpod(keepAlive: true)
class CacheManager extends _$CacheManager {
  @override
  CacheState build() {
    // 延后到微任务中触发首次磁盘扫描，避免在 build 阶段同步修改 state。
    Future.microtask(() async {
      if (ref.mounted) await refresh();
    });
    return CacheState(config: CacheConfig.fromPrefs());
  }

  /// 重新统计网络图片缓存与受管临时目录的磁盘占用。
  Future<void> refresh() async {
    state = state.copyWith(isLoading: true, clearMessage: true);

    try {
      final info = await const CacheService().getCacheInfo();
      if (ref.mounted) state = state.copyWith(info: info, isLoading: false);
    } catch (e) {
      if (ref.mounted) {
        state = state.copyWith(isLoading: false, message: '获取缓存信息失败: $e');
      }
    }
  }

  /// 校验并持久化新缓存策略，然后从偏好重读以同步状态。
  Future<void> updateConfig(CacheConfig newConfig) async {
    await newConfig.saveToPrefs();
    if (!ref.mounted) return;
    state = state.copyWith(config: CacheConfig.fromPrefs(), message: '配置已更新');
  }

  Future<void> clearImageCache() =>
      _clear(const CacheService().clearImageCache, '图片缓存已清理');

  Future<void> clearTempCache() =>
      _clear(const CacheService().clearTempCache, '临时文件已清理');

  Future<void> clearAllCache() =>
      _clear(const CacheService().clearAllCache, '所有缓存已清理');

  // 以 isClearing 互斥并发清理，结束后复测容量并在仍挂载时写回状态。
  Future<void> _clear(Future<void> Function() clear, String success) async {
    if (state.isClearing) return;
    state = state.copyWith(isClearing: true, clearMessage: true);
    try {
      await clear();
      final info = await const CacheService().getCacheInfo();
      if (ref.mounted) {
        state = state.copyWith(info: info, isClearing: false, message: success);
      }
    } catch (error) {
      if (ref.mounted) {
        state = state.copyWith(isClearing: false, message: '清理失败：$error');
      }
    }
  }
}
