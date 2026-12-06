// 共享工具保持格式与边界行为，网络错误在映射前后保留取消和重试语义。

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/core/utils/util.dart';

void main() {
  // 覆盖单位边界、跨平台路径、分块余项和时长格式。
  group('core/utils', () {
    test('formatFileSize covers B/KB/MB/GB', () {
      expect(formatFileSize(0), '0 B');
      expect(formatFileSize(512), '512 B');
      expect(formatFileSize(1536), '1.5 KB');
      expect(formatFileSize(2 * 1024 * 1024), '2.0 MB');
      expect(formatFileSize(3 * 1024 * 1024 * 1024), '3.00 GB');
    });

    test('fileNameOf handles POSIX, Windows, and bare filenames', () {
      expect(fileNameOf('a/b/c.jpg'), 'c.jpg');
      expect(fileNameOf(r'C:\media\2026\clip.mp4'), 'clip.mp4');
      expect(fileNameOf(r'a/b\c.png'), 'c.png');
      expect(fileNameOf('plain.txt'), 'plain.txt');
    });

    test('chunks splits evenly and preserves trailing remainder', () {
      expect(chunks<int>([], 3).toList(), isEmpty);
      expect(chunks([1, 2, 3, 4, 5], 2).toList(), [
        [1, 2],
        [3, 4],
        [5],
      ]);
      expect(chunks([1, 2], 5).toList(), [
        [1, 2],
      ]);
    });

    test(
      'formatDuration handles sub-hour, multi-hour, and negative durations',
      () {
        expect(formatDuration(Duration.zero), '00:00');
        expect(formatDuration(const Duration(seconds: -5)), '00:00');
        expect(formatDuration(const Duration(minutes: 4, seconds: 9)), '04:09');
        expect(
          formatDuration(const Duration(hours: 2, minutes: 3, seconds: 4)),
          '2:03:04',
        );
      },
    );
  });

  // 取消与 4xx 立即结束业务重试，瞬态故障只在预算内重试。
  group('ApiClient error mapping', () {
    final req = RequestOptions(path: '/API/test');

    test('cancel error sets isCanceled and is not transient', () {
      final cancel = DioException(
        requestOptions: req,
        type: DioExceptionType.cancel,
      );
      final mapped = ApiClient.mapError(cancel);
      expect(mapped.isCanceled, isTrue);
      expect(ApiClient.isCancelError(cancel), isTrue);
      expect(ApiClient.isCancelError(mapped), isTrue);
      expect(ApiClient.isTransientError(cancel), isFalse);
      expect(ApiClient.isTransientError(mapped), isFalse);
    });

    test('4xx is not transient while 5xx and timeouts are transient', () {
      final badRequest = DioException(
        requestOptions: req,
        type: DioExceptionType.badResponse,
        response: Response(requestOptions: req, statusCode: 400),
      );
      final serverErr = DioException(
        requestOptions: req,
        type: DioExceptionType.badResponse,
        response: Response(requestOptions: req, statusCode: 503),
      );
      final timeout = DioException(
        requestOptions: req,
        type: DioExceptionType.connectionTimeout,
      );

      expect(ApiClient.isTransientError(badRequest), isFalse);
      expect(
        ApiClient.isTransientError(ApiClient.mapError(badRequest)),
        isFalse,
      );
      expect(ApiClient.isTransientError(serverErr), isTrue);
      expect(ApiClient.isTransientError(ApiClient.mapError(serverErr)), isTrue);
      expect(ApiClient.isTransientError(timeout), isTrue);
    });

    test('guard wraps DioException into ApiException', () async {
      await expectLater(
        () => ApiClient.guard<void>(
          () async => throw DioException(
            requestOptions: req,
            type: DioExceptionType.connectionError,
          ),
        ),
        throwsA(isA<ApiException>()),
      );
    });

    test(
      'operation retries are bounded and stop on rejection or cancellation',
      () async {
        final faults = [
          (const ApiException('忙', statusCode: 503), [1, 2]),
          (const ApiException('冲突', statusCode: 409), <int>[]),
          (const ApiException('取消', isCanceled: true), <int>[]),
        ];
        for (final (error, expectedRetries) in faults) {
          final delays = <int>[];
          var attempts = 0;
          await expectLater(
            ApiClient.retryTransient<void>(
              () async {
                attempts++;
                throw error;
              },
              retries: 2,
              delay: (retry) {
                delays.add(retry);
                return Duration.zero;
              },
            ),
            throwsA(same(error)),
          );
          expect(delays, expectedRetries);
          expect(attempts, expectedRetries.length + 1);
        }
      },
    );
  });
}
