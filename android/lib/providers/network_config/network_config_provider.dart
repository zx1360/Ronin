// 服务器连接配置与连通性探测 Provider：持久化多主机列表与 API Key，提供 mDNS 局域网发现与按地址缓存的健康探测。

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/core/services/network/api_client.dart';
import 'package:torrid/core/services/network/mdns_discovery.dart';
import 'package:torrid/core/services/storage/prefs_service.dart';
import 'package:torrid/core/utils/util.dart';

part 'network_config_provider.g.dart';

/// 单条 Monarch 服务器配置，以稳定 UUID 标识列表项，便于增删配置时保留对应探测状态。
class HostConfig {
  final String id;
  final String host;
  final String port;

  const HostConfig({required this.id, required this.host, required this.port});

  factory HostConfig.create({String host = '', String port = ''}) {
    return HostConfig(id: generateId(), host: host, port: port);
  }

  HostConfig copyWith({String? host, String? port}) {
    return HostConfig(id: id, host: host ?? this.host, port: port ?? this.port);
  }

  /// `"host:port"` 形式地址，用作连通性探测缓存键与服务发现去重键。
  String get address => '$host:$port';

  Map<String, dynamic> toJson() => {'id': id, 'host': host, 'port': port};

  factory HostConfig.fromJson(dynamic json) {
    if (json is Map<String, dynamic>) {
      return HostConfig(
        id: json['id'] as String,
        host: (json['host'] ?? '').toString(),
        port: (json['port'] ?? '').toString(),
      );
    }
    return HostConfig.create();
  }

  bool get isValid => host.isNotEmpty && port.isNotEmpty;
}

/// 网络配置聚合状态，承载多主机列表、当前激活索引、API Key 与 mDNS 发现进度。
class NetworkConfigState {
  final String apiKey;
  final List<HostConfig> configs;
  final int activeIndex;

  /// 是否正在执行 mDNS 服务发现，用于防止并发扫描并驱动局部加载提示。
  final bool isDiscovering;

  final String? message;

  const NetworkConfigState({
    this.apiKey = '',
    this.configs = const [],
    this.activeIndex = 0,
    this.isDiscovering = false,
    this.message,
  });

  NetworkConfigState copyWith({
    String? apiKey,
    List<HostConfig>? configs,
    int? activeIndex,
    bool? isDiscovering,
    String? message,
    bool clearMessage = false,
  }) {
    return NetworkConfigState(
      apiKey: apiKey ?? this.apiKey,
      configs: configs ?? this.configs,
      activeIndex: activeIndex ?? this.activeIndex,
      isDiscovering: isDiscovering ?? this.isDiscovering,
      message: clearMessage ? null : (message ?? this.message),
    );
  }

  HostConfig? get activeConfig {
    if (activeIndex >= 0 && activeIndex < configs.length) {
      return configs[activeIndex];
    }
    return null;
  }

  /// 当前激活主机的展示用地址，未配置时返回 `'未配置'`。
  String get serverAddress {
    final config = activeConfig;
    if (config == null || !config.isValid) return '未配置';
    return config.address;
  }
}

/// 持久化并管理服务器列表、激活主机及 API Key；[ApiClientManager] 监听此状态派生 HTTP 客户端。
@Riverpod(keepAlive: true)
class NetworkConfigManager extends _$NetworkConfigManager {
  static const String _hostsKey = 'PC_HOST_LIST';
  static const String _activeIndexKey = 'PC_ACTIVE_INDEX';

  @override
  NetworkConfigState build() {
    // 同步加载持久化配置，保证首个消费者（如 ApiClientManager）在首帧即可拿到有效地址。
    return _loadState();
  }

  NetworkConfigState _loadState() {
    try {
      final prefs = PrefsService().prefs;
      final apiKey = prefs.getString("API_KEY") ?? "";
      var activeIndex = prefs.getInt(_activeIndexKey) ?? 0;

      final List<HostConfig> configs = [];
      final raw = prefs.getString(_hostsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          configs.addAll(decoded.map((e) => HostConfig.fromJson(e)));
        }
      }

      // 始终保留至少一条占位配置，确保编辑表单与激活索引约束成立。
      if (configs.isEmpty) configs.add(HostConfig.create());

      if (activeIndex < 0 || activeIndex >= configs.length) {
        activeIndex = 0;
      }

      return NetworkConfigState(
        apiKey: apiKey,
        configs: configs,
        activeIndex: activeIndex,
      );
    } catch (e) {
      return NetworkConfigState(message: '加载配置失败: $e');
    }
  }

  Future<void> _persist() async {
    final prefs = PrefsService().prefs;
    await prefs.setString(
      _hostsKey,
      jsonEncode(state.configs.map((e) => e.toJson()).toList()),
    );
    await prefs.setInt(_activeIndexKey, state.activeIndex);
  }

  Future<void> saveApiKey(String apiKey) async {
    final trimmedKey = apiKey.trim();
    await PrefsService().prefs.setString("API_KEY", trimmedKey);
    state = state.copyWith(apiKey: trimmedKey, message: 'API Key已保存');
  }

  Future<void> saveConfig(int index, String host, String port) async {
    if (index < 0 || index >= state.configs.length) return;

    final newConfigs = List<HostConfig>.from(state.configs);
    newConfigs[index] = newConfigs[index].copyWith(
      host: host.trim(),
      port: port.trim(),
    );
    state = state.copyWith(configs: newConfigs);
    await _persist();
    state = state.copyWith(message: '配置已保存');
  }

  Future<void> activateConfig(int index) async {
    if (index < 0 || index >= state.configs.length) return;
    if (index == state.activeIndex) return;

    state = state.copyWith(activeIndex: index);
    await _persist();
    state = state.copyWith(message: '已切换到该配置');
  }

  Future<void> addConfig() async {
    final newConfigs = List<HostConfig>.from(state.configs)
      ..add(HostConfig.create());
    state = state.copyWith(configs: newConfigs);
    await _persist();
  }

  /// 删除指定配置；列表仅剩 1 条时拒绝删除，删除当前激活项时回退激活首项。
  Future<void> removeConfig(int index) async {
    if (index < 0 || index >= state.configs.length) return;
    if (state.configs.length <= 1) return;

    final newConfigs = List<HostConfig>.from(state.configs)..removeAt(index);

    var newActiveIndex = state.activeIndex;
    if (index < newActiveIndex) {
      newActiveIndex--;
    } else if (index == newActiveIndex) {
      newActiveIndex = 0;
    }
    newActiveIndex = newActiveIndex.clamp(0, newConfigs.length - 1);

    state = state.copyWith(configs: newConfigs, activeIndex: newActiveIndex);
    await _persist();
    state = state.copyWith(message: '配置已删除');
  }

  Future<void> refresh() async {
    state = _loadState();
  }

  void clearMessage() {
    state = state.copyWith(clearMessage: true);
  }

  /// 扫描局域网内的 Monarch mDNS 服务，按 `host:port` 去重追加到列表但不自动切换激活项。
  Future<List<DiscoveredService>> discoverServices() async {
    if (state.isDiscovering) return [];

    state = state.copyWith(isDiscovering: true, message: '正在搜索局域网服务...');

    try {
      final discovered = await MDnsDiscovery.discover();

      if (discovered.isEmpty) {
        state = state.copyWith(
          isDiscovering: false,
          message: '未发现局域网内的 Monarch 服务。使用 VPN 时可手动填写服务器地址。',
        );
        return discovered;
      }

      int added = 0;
      final existingHosts = state.configs
          .where((c) => c.isValid)
          .map((c) => c.address)
          .toSet();

      final newConfigs = List<HostConfig>.from(state.configs);
      for (final svc in discovered) {
        final key = '${svc.host}:${svc.port}';
        if (!existingHosts.contains(key)) {
          newConfigs.add(
            HostConfig.create(host: svc.host, port: '${svc.port}'),
          );
          existingHosts.add(key);
          added++;
        }
      }

      if (added > 0) {
        state = state.copyWith(configs: newConfigs, isDiscovering: false);
        await _persist();
        state = state.copyWith(
          isDiscovering: false,
          message: '发现 $added 个新服务，已添加到列表',
        );
      } else {
        state = state.copyWith(
          isDiscovering: false,
          message: '发现的 ${discovered.length} 个服务均已存在',
        );
      }

      return discovered;
    } catch (e) {
      state = state.copyWith(isDiscovering: false, message: '服务发现失败: $e');
      return [];
    }
  }
}

/// 按 `"host:port"` 缓存 `/API/test` 健康探测结果，避免配置列表重建时重复请求。
///
/// 使用短超时且关闭重试的独立客户端，并在 provider 销毁或探测结束时取消请求与关闭连接。
@Riverpod(keepAlive: true)
Future<bool> serverReachable(Ref ref, String address) async {
  final token = CancelToken();
  final client = ApiClient(
    baseUrl: 'https://$address',
    connectTimeout: const Duration(seconds: 5),
    receiveTimeout: const Duration(seconds: 8),
    retryConnections: false,
  );
  ref.onDispose(token.cancel);

  try {
    final resp = await client.get('/API/test', cancelToken: token);
    return resp.statusCode == 200;
  } catch (_) {
    return false;
  } finally {
    client.close();
  }
}
