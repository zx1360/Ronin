// Drift 共享自定义类型转换器：统一 SQLite 整数微秒时间戳与 UTC DateTime 的映射。

import 'package:drift/drift.dart';

/// 将 UTC [DateTime] 与 SQLite `INTEGER`（Unix 微秒时间戳）互转，供 `.drift` 表通过 `MAPPED BY` 引用。
///
/// 读出时固定构造 UTC 时间，保证跨时区版本与墓碑比较语义一致。
class EpochMicros extends TypeConverter<DateTime, int> {
  const EpochMicros();

  @override
  DateTime fromSql(int fromDb) =>
      DateTime.fromMicrosecondsSinceEpoch(fromDb, isUtc: true);

  @override
  int toSql(DateTime value) => value.microsecondsSinceEpoch;
}
