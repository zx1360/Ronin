import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/core/services/network/cert_trust.dart';
import 'package:torrid/core/widgets/async_value_widget/async_value_widget.dart';
import 'package:torrid/core/widgets/markdown_widget/md_viewer.dart';

class ProfileAbout extends StatefulWidget {
  const ProfileAbout({super.key});

  @override
  State<ProfileAbout> createState() => _ProfileAboutState();
}

class _ProfileAboutState extends State<ProfileAbout> {
  static const _readmeUrl =
      'https://raw.githubusercontent.com/zx1360/Torrid/refs/heads/main/README.md';

  late final Dio _dio = CertTrust.createDio(
    options: BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
    ),
  );
  CancelToken _token = CancelToken();
  String? _content;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _token.cancel();
    _dio.close();
    super.dispose();
  }

  Future<void> _load() async {
    _token.cancel();
    final token = _token = CancelToken();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final resp = await _dio.get<String>(_readmeUrl, cancelToken: token);
      if (!mounted || token.isCancelled) return;
      if (resp.statusCode == 200 && resp.data != null) {
        setState(() {
          _content = resp.data;
          _loading = false;
        });
      } else {
        setState(() {
          _error = '请求失败（HTTP ${resp.statusCode}）';
          _loading = false;
        });
      }
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      setState(() {
        _error = ApiClient.mapError(e).message;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) return ErrorView(message: _error!, onRetry: _load);
    return MdViewer(data: _content ?? '');
  }
}
