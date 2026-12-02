// Booklet 数据源层 Provider：暴露样式与打卡记录的数据库实时流，并派生带统计数据的样式列表。
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:torrid/features/booklet/models/record.dart';
import 'package:torrid/features/booklet/models/style.dart';
import 'package:torrid/features/booklet/providers/routine_service_provider.dart';
import 'package:torrid/features/booklet/storage/booklet_store.dart';

/// 监听本机 `booklet_styles` 表原始行流（统计字段尚未填充）。
final styleStreamProvider = StreamProvider.autoDispose<List<Style>>(
  (ref) => ref.watch(bookletStoreProvider).watchStyles(),
);

/// 监听本机 `booklet_records` 表按日期倒序排列的记录流。
final recordStreamProvider = StreamProvider.autoDispose<List<Record>>(
  (ref) => ref.watch(bookletStoreProvider).watchRecords(),
);

/// 结合 [allRecordsProvider] 实时重算统计字段后的全部样式；底层流出错时向上抛出。
final allStylesProvider = Provider.autoDispose<List<Style>>((ref) {
  final styles = ref.watch(styleStreamProvider);
  if (styles.hasError) throw styles.error!;
  return stylesWithStats(styles.value ?? [], ref.watch(allRecordsProvider));
});

/// 当前已加载的全部打卡记录列表；底层流尚未发出时返回空表，出错时向上抛出。
final allRecordsProvider = Provider.autoDispose<List<Record>>((ref) {
  final records = ref.watch(recordStreamProvider);
  if (records.hasError) throw records.error!;
  return records.value ?? [];
});
