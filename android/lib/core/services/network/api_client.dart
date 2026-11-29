import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:torrid/core/services/network/cert_trust.dart';

/// 统一 API 异常
///
/// 将底层 [DioException] 归一化为对用户友好的消息，并保留原始错误。
/// 所有网络层错误都应通过 [ApiClient.mapError] 映射为 [ApiException]，
/// 避免 UI 直接处理底层协议细节。
class ApiException implements Exception {
  final String message;
  final int? statusCode;
  final bool isCanceled;
  final Object? cause;

  const ApiException(
    this.message, {
    this.statusCode,
    this.isCanceled = false,
    this.cause,
  });

  @override
  String toString() => message;
}

class ApiClient {
  final Dio _dio = CertTrust.createDio();
  final String baseUrl;
  final String? apiKey;
  late final Map<String, String> headers;

  ApiClient({
    required this.baseUrl,
    this.apiKey,
    bool retryConnections = true,
  }) {
    if (baseUrl.isNotEmpty) {
      _dio.options.baseUrl = baseUrl;
    }
    _dio.options.connectTimeout = const Duration(seconds: 8);
    _dio.options.receiveTimeout = const Duration(seconds: 15);
    final key = apiKey;
    headers = key == null || key.isEmpty
        ? const {}
        : Map.unmodifiable({'X-API-Key': key});
    _dio.options.headers.addAll(headers);
    // 统一请求生命周期：幂等 GET 请求在连接类错误时自动重试
    if (retryConnections) _dio.interceptors.add(_RetryInterceptor(_dio));
  }

  void close() => _dio.close();

  /// 将底层异常归一化为 [ApiException]
  ///
  /// 非 [DioException] 的错误原样包装，保证调用方始终拿到可读信息。
  static ApiException mapError(Object error) {
    if (error is ApiException) return error;
    if (error is DioException) {
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
          return ApiException('连接超时，请检查服务器地址或网络', cause: error);
        case DioExceptionType.connectionError:
          return ApiException('无法连接服务器，请检查地址或网络', cause: error);
        case DioExceptionType.badCertificate:
          return ApiException('证书校验失败', cause: error);
        case DioExceptionType.badResponse:
          return ApiException(
            '服务器响应异常 (HTTP ${error.response?.statusCode ?? '-'})${error.response?.data is Map && error.response?.data['error'] is String ? '：${error.response?.data['error']}' : ''}',
            statusCode: error.response?.statusCode,
            cause: error,
          );
        case DioExceptionType.cancel:
          return ApiException('请求已取消', isCanceled: true, cause: error);
        case DioExceptionType.unknown:
          return ApiException(error.message ?? '网络请求失败', cause: error);
      }
    }
    return ApiException(error.toString(), cause: error);
  }

  /// 是否为主动取消引起的异常（兼容原始 [DioException] 与已映射的 [ApiException]）。
  static bool isCancelError(Object error) =>
      (error is ApiException && error.isCanceled) ||
      (error is DioException && error.type == DioExceptionType.cancel);

  /// 是否属于可重试的瞬时故障（连接/超时/5xx）；取消与 4xx 客户端错误绝不重试。
  static bool isTransientError(Object error) {
    if (isCancelError(error)) return false;
    final status = switch (error) {
      ApiException(:final statusCode) => statusCode,
      DioException(:final response) => response?.statusCode,
      _ => null,
    };
    if (status != null && status >= 400 && status < 500) return false;
    return true;
  }

  /// 执行网络调用并统一将异常归一化为 [ApiException]。
  static Future<T> guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } catch (e) {
      throw mapError(e);
    }
  }

  Future<Response> get(
    String path, {
    Map<String, dynamic>? queryParams,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
    Duration? receiveTimeout,
  }) async {
    return _dio.get(
      path,
      queryParameters: queryParams,
      cancelToken: cancelToken,
      onReceiveProgress: onReceiveProgress,
      options: Options(receiveTimeout: receiveTimeout),
    );
  }

  /// GET请求，专门用于获取二进制数据（如图片）
  Future<Response<Uint8List>> getBinary(
    String path, {
    Map<String, dynamic>? queryParams,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
    Duration? receiveTimeout,
  }) async {
    return _dio.get<Uint8List>(
      path,
      queryParameters: queryParams,
      cancelToken: cancelToken,
      onReceiveProgress: onReceiveProgress,
      options: Options(
        responseType: ResponseType.bytes,
        receiveTimeout: receiveTimeout,
      ),
    );
  }

  Future<Response> download(
    String path,
    String savePath, {
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
  }) => _dio.download(
    path,
    savePath,
    cancelToken: cancelToken,
    onReceiveProgress: onReceiveProgress,
    options: Options(receiveTimeout: const Duration(minutes: 2)),
  );

  Future<Response> postJson(
    String path, {
    required Map<String, dynamic> data,
    CancelToken? cancelToken,
    ProgressCallback? onSendProgress,
    Duration? receiveTimeout,
  }) async {
    return _dio.post(
      path,
      data: data,
      cancelToken: cancelToken,
      onSendProgress: onSendProgress,
      options: Options(
        contentType: 'application/json',
        receiveTimeout: receiveTimeout,
      ),
    );
  }

  Future<Response> putJson(
    String path, {
    required Map<String, dynamic> data,
    CancelToken? cancelToken,
  }) async {
    return _dio.put(
      path,
      data: data,
      cancelToken: cancelToken,
      options: Options(contentType: 'application/json'),
    );
  }

  Future<Response> patchJson(
    String path, {
    required Map<String, dynamic> data,
    CancelToken? cancelToken,
  }) async {
    return _dio.patch(
      path,
      data: data,
      cancelToken: cancelToken,
      options: Options(contentType: 'application/json'),
    );
  }

  Future<Response> delete(
    String path, {
    Map<String, dynamic>? queryParams,
    CancelToken? cancelToken,
  }) async {
    return _dio.delete(
      path,
      queryParameters: queryParams,
      cancelToken: cancelToken,
    );
  }

  /// POST 流式请求（逐块返回响应体，用于 NDJSON/SSE 类增量接口）。
  ///
  /// 刻意不按状态码抛错：调用方需要读取错误响应体，给出服务端的具体原因。
  /// [receiveTimeout] 只作用于"响应头到达前"，模型冷启动可能等待数十秒。
  Future<Response<ResponseBody>> postStream(
    String path, {
    required Map<String, dynamic> data,
    CancelToken? cancelToken,
    Duration receiveTimeout = const Duration(minutes: 5),
  }) {
    return _dio.post(
      path,
      data: data,
      cancelToken: cancelToken,
      options: Options(
        contentType: 'application/json',
        responseType: ResponseType.stream,
        receiveTimeout: receiveTimeout,
        validateStatus: (_) => true,
      ),
    );
  }

  // POST请求, 可以上传json数据和文件.
  Future<Response> post(
    String path, {
    Map<String, dynamic>? jsonData,
    List<File>? files,
    CancelToken? cancelToken,
    ProgressCallback? onSendProgress,
  }) async {
    final formData = FormData();
    if (jsonData != null) {
      jsonData.forEach((key, value) {
        formData.fields.add(MapEntry(key, value));
      });
    }
    if (files != null) {
      for (var file in files) {
        formData.files.add(
          MapEntry(
            "files",
            await MultipartFile.fromFile(
              file.path,
              filename: p.basename(file.path),
            ),
          ),
        );
      }
    }
    return _dio.post(
      path,
      data: formData,
      cancelToken: cancelToken,
      onSendProgress: onSendProgress,
    );
  }
}

/// GET 请求自动重试拦截器
///
/// 仅对幂等的 GET 请求在连接类错误（超时/连接失败）时自动重试，
/// 不重试业务错误（4xx/5xx）与主动取消，避免产生副作用或重复请求。
class _RetryInterceptor extends Interceptor {
  static const int _maxRetries = 1;
  static const String _retryCountKey = '__retryCount';

  final Dio _dio;

  _RetryInterceptor(this._dio);

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final options = err.requestOptions;

    final canRetry =
        options.method == 'GET' &&
        _isConnectionError(err.type) &&
        (options.cancelToken?.isCancelled != true) &&
        _attempts(options) < _maxRetries;

    if (!canRetry) {
      handler.next(err);
      return;
    }

    options.extra[_retryCountKey] = _attempts(options) + 1;
    try {
      final response = await _dio.fetch(options);
      handler.resolve(response);
    } catch (e) {
      handler.next(e is DioException ? e : err);
    }
  }

  bool _isConnectionError(DioExceptionType type) {
    return type == DioExceptionType.connectionTimeout ||
        type == DioExceptionType.sendTimeout ||
        type == DioExceptionType.receiveTimeout ||
        type == DioExceptionType.connectionError;
  }

  int _attempts(RequestOptions options) => options.extra[_retryCountKey] ?? 0;
}
