import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Dart 网络请求与 Android 播放器共用内置后端证书。
class CertTrust {
  CertTrust._();

  static SecurityContext? _securityContext;
  static List<int>? _trustedCertificate;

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
