// Monarch API 客户端 Provider：随活跃主机配置或 API Key 变更派生并托管 ApiClient 生命周期。

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/providers/network_config/network_config_provider.dart';

part 'api_client_provider.g.dart';

/// 常驻 Monarch 客户端管理器：通过 `select` 仅监听 `activeConfig` 与 `apiKey`，
/// 避免 mDNS 发现状态或提示文案变化触发重建；重建或销毁时自动关闭旧连接池。
@Riverpod(keepAlive: true)
class ApiClientManager extends _$ApiClientManager {
  @override
  ApiClient build() {
    final activeConfig = ref.watch(
      networkConfigManagerProvider.select((s) => s.activeConfig),
    );
    final apiKey = ref.watch(
      networkConfigManagerProvider.select((s) => s.apiKey),
    );

    final baseUrl = (activeConfig != null && activeConfig.isValid)
        ? 'https://${activeConfig.host}:${activeConfig.port}'
        : '';
    final client = ApiClient(
      baseUrl: baseUrl,
      apiKey: apiKey.isEmpty ? null : apiKey,
    );
    ref.onDispose(client.close);
    return client;
  }
}
