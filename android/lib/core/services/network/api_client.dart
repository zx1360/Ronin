// Monarch HTTP 客户端封装：注入自签证书信任与认证头、统一错误语义映射、GET 连接单次重试与流式/表单请求。

import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:torrid/core/services/network/cert_trust.dart';

/// 规整后的网络与接口异常，供业务层区分用户取消、4xx 明确拒绝与可重试瞬态故障。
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

/// 面向 Monarch 后端的 Dio 封装，默认开启内置证书校验、按需注入 `X-API-Key` 并对 GET 连接故障单次补发。
class ApiClient {
  final Dio _dio = CertTrust.createDio();
  final String baseUrl;
  final String? apiKey;
  late final Map<String, String> headers;

  ApiClient({
    required this.baseUrl,
    this.apiKey,
    Duration connectTimeout = const Duration(seconds: 8),
    Duration receiveTimeout = const Duration(seconds: 15),
    bool retryConnections = true,
  }) {
    _dio.options
      ..baseUrl = baseUrl
      ..connectTimeout = connectTimeout
      ..receiveTimeout = receiveTimeout;
    final key = apiKey;
    headers = key == null || key.isEmpty
        ? const {}
        : Map.unmodifiable({'X-API-Key': key});
    _dio.options.headers.addAll(headers);
    if (retryConnections) _dio.interceptors.add(_RetryInterceptor(_dio));
  }

  void close() => _dio.close();

  /// 将 Dio 或未知异常映射为用户可读的 [ApiException]，保留 HTTP 状态码与服务端 `error` 字段。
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
          final status = error.response?.statusCode;
          final data = error.response?.data;
          final detail = data is Map ? data['error'] : null;
          return ApiException(
            '服务器响应异常 (HTTP ${status ?? '-'})'
            '${detail is String ? '：$detail' : ''}',
            statusCode: status,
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

  /// 判断异常是否源于主动取消请求。
  static bool isCancelError(Object error) =>
      (error is ApiException && error.isCanceled) ||
      (error is DioException && error.type == DioExceptionType.cancel);

  /// 判断异常是否为可重试瞬态故障：排除主动取消及 4xx 客户端拒绝，无状态码或 5xx 视为瞬态。
  static bool isTransientError(Object error) {
    if (isCancelError(error)) return false;
    final status = switch (error) {
      ApiException(:final statusCode) => statusCode,
      DioException(:final response) => response?.statusCode,
      _ => null,
    };
    return status == null || status < 400 || status >= 500;
  }

  /// 执行请求并将任意抛出异常统一转换为 [ApiException]。
  static Future<T> guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } catch (e) {
      throw mapError(e);
    }
  }

  /// 对整段业务操作做有界瞬态重试；仅当 [isTransientError] 为真时按 [delay] 退避，拦截器本身只重试单次 GET 连接故障。
  static Future<T> retryTransient<T>(
    Future<T> Function() action, {
    required int retries,
    required Duration Function(int retry) delay,
  }) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await action();
      } catch (error) {
        if (attempt >= retries || !isTransientError(error)) rethrow;
        await Future<void>.delayed(delay(attempt + 1));
      }
    }
  }

  Future<Response<T>> get<T>(
    String path, {
    Map<String, dynamic>? queryParams,
    CancelToken? cancelToken,
    Duration? receiveTimeout,
    ResponseType? responseType,
  }) => _dio.get<T>(
    path,
    queryParameters: queryParams,
    cancelToken: cancelToken,
    options: Options(
      responseType: responseType,
      receiveTimeout: receiveTimeout,
    ),
  );

  Future<Response<Uint8List>> getBinary(
    String path, {
    Map<String, dynamic>? queryParams,
    CancelToken? cancelToken,
    Duration? receiveTimeout,
  }) => get<Uint8List>(
    path,
    queryParams: queryParams,
    cancelToken: cancelToken,
    receiveTimeout: receiveTimeout,
    responseType: ResponseType.bytes,
  );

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
    Duration? receiveTimeout,
  }) => _sendJson('POST', path, data, cancelToken, receiveTimeout);

  Future<Response> putJson(
    String path, {
    required Map<String, dynamic> data,
    CancelToken? cancelToken,
  }) => _sendJson('PUT', path, data, cancelToken);

  Future<Response> patchJson(
    String path, {
    required Map<String, dynamic> data,
    CancelToken? cancelToken,
  }) => _sendJson('PATCH', path, data, cancelToken);

  Future<Response> _sendJson(
    String method,
    String path,
    Map<String, dynamic> data,
    CancelToken? cancelToken, [
    Duration? receiveTimeout,
  ]) => _dio.request(
    path,
    data: data,
    cancelToken: cancelToken,
    options: Options(
      method: method,
      contentType: 'application/json',
      receiveTimeout: receiveTimeout,
    ),
  );

  Future<Response> delete(
    String path, {
    Map<String, dynamic>? queryParams,
    CancelToken? cancelToken,
  }) =>
      _dio.delete(path, queryParameters: queryParams, cancelToken: cancelToken);

  /// 保留非 2xx 响应体，供 NDJSON 调用方读取流开始前的 JSON 错误。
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

  Future<Response> postMultipart(
    String path, {
    required Map<String, String> fields,
    required List<File> files,
    ProgressCallback? onSendProgress,
  }) async {
    final formData = FormData()..fields.addAll(fields.entries);
    for (final file in files) {
      formData.files.add(
        MapEntry('files', await MultipartFile.fromFile(file.path)),
      );
    }
    return _dio.post(path, data: formData, onSendProgress: onSendProgress);
  }
}

/// GET 连接失败时至多补发一次。
class _RetryInterceptor extends Interceptor {
  static const _retriedKey = 'connectionRetried';

  final Dio _dio;

  _RetryInterceptor(this._dio);

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final options = err.requestOptions;

    if (options.method != 'GET' ||
        options.extra[_retriedKey] == true ||
        options.cancelToken?.isCancelled == true ||
        !_isConnectionError(err.type)) {
      handler.next(err);
      return;
    }

    options.extra[_retriedKey] = true;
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
}
