// Booklet 存储层依赖注入 Provider，绑定本机 AppDatabase。
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/core/services/storage/app_database.dart';
import 'package:torrid/features/booklet/storage/booklet_store.dart';

/// 提供绑定到当前 [appDatabaseProvider] 的 [BookletStore] 实例。
final bookletStoreProvider = Provider(
  (ref) => BookletStore(ref.watch(appDatabaseProvider)),
);
