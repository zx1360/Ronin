// 后端自签证书信任初始化：加载内置 res/raw/server.crt，配置全局 HttpOverrides 与 Dio 证书钉扎。

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Dart 侧网络请求与 Android 原生播放器共用内置 `res/raw/server.crt` 证书。
///
/// 除将证书写入 `SecurityContext` 外，还通过 DER 字节精确比对覆盖 `badCertificateCallback`，
/// 以便局域网按 IP 地址直连自签 HTTPS 服务时仍只信任内置后端证书。
class CertTrust {
  CertTrust._();

  static SecurityContext? _securityContext;
  static List<int>? _trustedCertificate;

  /// 幂等初始化受信任证书上下文并注册全局 [HttpOverrides]（覆盖 `Image.network` 等标准 HTTP 客户端）。
  static Future<void> init() async {
    if (_securityContext != null) return;
    final certBytes = await rootBundle.load(
      'android/app/src/main/res/raw/server.crt',
    );
    final bytes = certBytes.buffer.asUint8List(
      certBytes.offsetInBytes,
      certBytes.lengthInBytes,
    );
    final pem = utf8.decode(bytes);
    final body = RegExp(
      r'-----BEGIN CERTIFICATE-----([\s\S]+?)-----END CERTIFICATE-----',
    ).firstMatch(pem)?.group(1);
    if (body == null) throw const FormatException('后端证书格式无效');
    final trusted = base64Decode(body.replaceAll(RegExp(r'\s'), ''));
    final context = SecurityContext(withTrustedRoots: true)
      ..setTrustedCertificatesBytes(bytes);
    _trustedCertificate = trusted;
    _securityContext = context;
    HttpOverrides.global = _TrustedCertHttpOverrides(context);
  }

  /// 创建挂载内置证书上下文与 DER 校验回调的 [Dio] 实例。
  static Dio createDio() {
    return Dio()
      ..httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () {
          final client = HttpClient(context: _securityContext);
          client.badCertificateCallback = _verifyCert;
          return client;
        },
      );
  }

  static bool _verifyCert(X509Certificate cert, String host, int port) {
    return _trustedCertificate != null &&
        listEquals(cert.der, _trustedCertificate);
  }
}

class _TrustedCertHttpOverrides extends HttpOverrides {
  final SecurityContext _context;
  _TrustedCertHttpOverrides(this._context);

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context ?? _context);
    client.badCertificateCallback = CertTrust._verifyCert;
    return client;
  }
}
