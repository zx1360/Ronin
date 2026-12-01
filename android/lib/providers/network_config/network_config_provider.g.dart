// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'network_config_provider.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(NetworkConfigManager)
final networkConfigManagerProvider = NetworkConfigManagerProvider._();

final class NetworkConfigManagerProvider
    extends $NotifierProvider<NetworkConfigManager, NetworkConfigState> {
  NetworkConfigManagerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'networkConfigManagerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$networkConfigManagerHash();

  @$internal
  @override
  NetworkConfigManager create() => NetworkConfigManager();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(NetworkConfigState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<NetworkConfigState>(value),
    );
  }
}

String _$networkConfigManagerHash() =>
    r'b7d2c3ef87fcc9bf190050bec47753e89ea0db91';

abstract class _$NetworkConfigManager extends $Notifier<NetworkConfigState> {
  NetworkConfigState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<NetworkConfigState, NetworkConfigState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<NetworkConfigState, NetworkConfigState>,
              NetworkConfigState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

/// 按地址缓存探测结果，避免列表重建时重复发请求。

@ProviderFor(serverReachable)
final serverReachableProvider = ServerReachableFamily._();

/// 按地址缓存探测结果，避免列表重建时重复发请求。

final class ServerReachableProvider
    extends $FunctionalProvider<AsyncValue<bool>, bool, FutureOr<bool>>
    with $FutureModifier<bool>, $FutureProvider<bool> {
  /// 按地址缓存探测结果，避免列表重建时重复发请求。
  ServerReachableProvider._({
    required ServerReachableFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'serverReachableProvider',
         isAutoDispose: false,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$serverReachableHash();

  @override
  String toString() {
    return r'serverReachableProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $FutureProviderElement<bool> $createElement($ProviderPointer pointer) =>
      $FutureProviderElement(pointer);

  @override
  FutureOr<bool> create(Ref ref) {
    final argument = this.argument as String;
    return serverReachable(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is ServerReachableProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$serverReachableHash() => r'167ea50d4d30c0270fd84061704f2abc70f6e2cc';

/// 按地址缓存探测结果，避免列表重建时重复发请求。

final class ServerReachableFamily extends $Family
    with $FunctionalFamilyOverride<FutureOr<bool>, String> {
  ServerReachableFamily._()
    : super(
        retry: null,
        name: r'serverReachableProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: false,
      );

  /// 按地址缓存探测结果，避免列表重建时重复发请求。

  ServerReachableProvider call(String address) =>
      ServerReachableProvider._(argument: address, from: this);

  @override
  String toString() => r'serverReachableProvider';
}
