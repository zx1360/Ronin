import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:torrid/core/services/debug/logging_service.dart';
import 'package:torrid/core/services/network/cert_trust.dart';
import 'package:torrid/core/services/personalization/personalization_service.dart';
import 'package:torrid/core/services/storage/app_database.dart';
import 'package:torrid/core/services/storage/cache_service.dart';
import 'package:torrid/core/services/storage/prefs_service.dart';
import 'package:torrid/features/comic/providers/download_task_provider.dart';
import 'package:torrid/features/home/widgets/default_background.dart';
import 'package:torrid/features/trace/trace_store.dart';
import 'package:torrid/features/trace/trace_timing.dart';

/// 启动初始化页：就绪后携随机背景图路径跳转首页。
class SplashPage extends ConsumerStatefulWidget {
  const SplashPage({super.key});

  @override
  ConsumerState<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends ConsumerState<SplashPage> {
  Object? _startupError;
  bool _initializing = false;

  @override
  void initState() {
    super.initState();
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.light,
        statusBarColor: Colors.transparent,
      ),
    );
    _initialize();
  }

  Future<void> _initialize() async {
    if (_initializing) return;
    _initializing = true;
    if (_startupError != null) setState(() => _startupError = null);
    try {
      await CertTrust.init();
      await PrefsService().initPrefs();
      try {
        await ref.read(appDatabaseProvider).initialize();
      } catch (_) {
        if (mounted) ref.invalidate(appDatabaseProvider);
        rethrow;
      }
      await ref.read(comicDownloadTasksProvider.notifier).initialize();
      unawaited(const CacheService().performStartupCleanup());

      final backgroundPath = PersonalizationService().getRandomBackgroundImage();
      if (mounted) await recoverTrace(context, ref.read(traceStoreProvider));
      if (mounted) {
        context.replaceNamed(
          'home',
          queryParameters: {'bgPath': backgroundPath ?? ''},
        );
      }
    } catch (error, stack) {
      AppLogger().error('本地数据初始化失败', error, stack);
      if (mounted) setState(() => _startupError = error);
    } finally {
      _initializing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const BackgroundWidget(),
        if (_startupError != null)
          Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('本地数据初始化失败，已有数据未被清除。'),
                      const SizedBox(height: 12),
                      Text(
                        '$_startupError',
                        maxLines: 8,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: _initialize,
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
