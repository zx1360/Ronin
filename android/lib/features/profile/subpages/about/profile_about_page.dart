// 关于应用页面：使用独立 ApiClient 拉取在线 README 文档并通过 MdViewer 渲染，退出时取消请求并关闭客户端。

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/core/widgets/async_value_widget/async_value_widget.dart';
import 'package:torrid/core/widgets/markdown_widget/md_viewer.dart';

/// 在线应用文档展示页，不依赖 Monarch 局域网连接配置。
class ProfileAboutPage extends StatefulWidget {
  const ProfileAboutPage({super.key});

  @override
  State<ProfileAboutPage> createState() => _ProfileAboutPageState();
}

class _ProfileAboutPageState extends State<ProfileAboutPage> {
  static const _readmeUrl =
      'https://raw.githubusercontent.com/zx1360/Torrid/refs/heads/main/README.md';

  final _client = ApiClient(
    baseUrl: '',
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 30),
    retryConnections: false,
  );
  CancelToken? _token;
  late Future<String> _readme = _load();

  @override
  void dispose() {
    _token?.cancel();
    _client.close();
    super.dispose();
  }

  Future<String> _load() async {
    _token?.cancel();
    final token = _token = CancelToken();
    final response = await _client.get<String>(_readmeUrl, cancelToken: token);
    if (response.statusCode != 200 || response.data == null) {
      throw ApiException('请求失败（HTTP ${response.statusCode}）');
    }
    return response.data!;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: _readme,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      if (snapshot.hasError) {
        return ErrorView(
          message: ApiClient.mapError(snapshot.error!).message,
          onRetry: () => setState(() => _readme = _load()),
        );
      }
      return MdViewer(data: snapshot.requireData);
    },
  );
}
