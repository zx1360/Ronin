// 时迹远端修订备份同步：手机端合并全量快照，以乐观锁 revision 写回并处理 409 重试。

import 'package:dio/dio.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/features/trace/trace_data.dart';
import 'package:torrid/features/trace/trace_store.dart';

/// 与 Monarch 同步时迹修订备份（`GET` 拉取 -> 本机事务合并 -> `PUT` 乐观锁回写）。
///
/// 协议约束：
/// - `revision == 0 && snapshot == null` 表示服务端尚未建立备份，视为空快照参与合并；
/// - 若 [TraceStore.mergeBackup] 返回 `null` 说明本地已不领先于远端，直接跳过回写；
/// - 回写携带基线 `revision`，服务端以乐观锁校验并返回 `revision + 1`；若并发写入触发 HTTP 409，
///   自动重新拉取并合并 1 次（总计最多 2 轮）；
/// - 合并与上传前均调用 [checkConnection]，防止中途切换服务器配置把快照写入错误主机。
Future<void> syncTraceBackup(
  TraceStore store,
  ApiClient client, {
  required void Function() checkConnection,
}) async {
  const path = '/API/user-data/trace/backup';
  if (client.baseUrl.isEmpty) throw const ApiException('请先配置后端连接');
  for (var attempt = 0; attempt < 2; attempt++) {
    final response = await client.get(path);
    if (response.statusCode != 200 || response.data is! Map<String, dynamic>) {
      throw ApiException('读取时迹备份失败（HTTP ${response.statusCode}）');
    }
    final data = response.data as Map<String, dynamic>;
    final revision = data['revision'];
    if (revision is! int || revision < 0 || !data.containsKey('snapshot')) {
      throw const FormatException('时迹备份修订号无效');
    }
    final remote = revision == 0 && data['snapshot'] == null
        ? TraceData([], [], [], [])
        : TraceData.fromJson(data['snapshot'] as Map<String, dynamic>);
    checkConnection();
    final snapshot = await store.mergeBackup(remote);
    if (snapshot == null) return;
    checkConnection();
    final Response<dynamic> saved;
    try {
      saved = await client.putJson(
        path,
        data: {'revision': revision, 'snapshot': snapshot.toJson()},
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 409) continue;
      rethrow;
    }
    if (saved.statusCode == 200 &&
        saved.data is Map &&
        saved.data['revision'] == revision + 1) {
      return;
    }
    if (saved.statusCode != 409) {
      throw ApiException('保存时迹备份失败（HTTP ${saved.statusCode}）');
    }
  }
  throw const ApiException('后端备份已更新，请重试同步');
}
