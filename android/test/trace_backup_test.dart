// 时迹备份遇到修订冲突时重新拉取，再提交一次。

import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/core/services/storage/app_database.dart';
import 'package:torrid/features/trace/trace_backup.dart';
import 'package:torrid/features/trace/trace_data.dart';
import 'package:torrid/features/trace/trace_store.dart';

class _ConflictOnceClient extends ApiClient {
  _ConflictOnceClient() : super(baseUrl: 'http://127.0.0.1:1', apiKey: 'test');

  int gets = 0;
  int puts = 0;

  @override
  Future<Response<T>> get<T>(
    String path, {
    Map<String, dynamic>? queryParams,
    CancelToken? cancelToken,
    Duration? receiveTimeout,
    ResponseType? responseType,
  }) async {
    gets++;
    final revision = gets == 1 ? 0 : 1;
    final payload = <String, dynamic>{
      'revision': revision,
      'snapshot': revision == 0 ? null : TraceData([], [], [], []).toJson(),
    };
    return Response<T>(
      requestOptions: RequestOptions(path: path),
      statusCode: 200,
      data: payload as T,
    );
  }

  @override
  Future<Response<dynamic>> putJson(
    String path, {
    required dynamic data,
    CancelToken? cancelToken,
    Duration? receiveTimeout,
  }) async {
    puts++;
    final options = RequestOptions(path: path);
    if (puts == 1) {
      throw DioException.badResponse(
        statusCode: 409,
        requestOptions: options,
        response: Response<dynamic>(requestOptions: options, statusCode: 409),
      );
    }
    return Response<dynamic>(
      requestOptions: options,
      statusCode: 200,
      data: {'revision': (data['revision'] as int) + 1},
    );
  }
}

void main() {
  // 首次 PUT 返回 409，断言只增加一次拉取与一次提交。
  test('syncTraceBackup 在 PUT 返回 Dio 409 时自动重拉并重试一次', () async {
    final dir = await Directory.systemTemp.createTemp('torrid-trace-');
    final db = AppDatabase(NativeDatabase.createInBackground(File('${dir.path}/t.sqlite')));
    addTearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });
    final store = TraceStore(db);
    await store.saveScene(name: '学习', color: '#4A90E2');

    final client = _ConflictOnceClient();
    await syncTraceBackup(store, client, checkConnection: () {});

    expect(client.gets, 2);
    expect(client.puts, 2);
  });
}
