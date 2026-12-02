// 应用偏好设置模型与 SharedPreferences 单例包装：承载个性化 JSON 结构并提供同步缓存读写。

import 'package:json_annotation/json_annotation.dart';
import 'package:shared_preferences/shared_preferences.dart';

part 'prefs_service.g.dart';

/// 个性化设置模型，JSON 序列化后存入 `PrefsService` 的 `preferences` 键并可整体备份同步。
@JsonSerializable()
class AppSettings {
  static const defaultMotto = '理想如星\n虽不能及,吾心往之';
  static const defaultNickname = '未设置昵称';
  static const defaultSignature = '这个人很懒，什么都没写~';

  /// 背景图相对键列表（如 `preferences/background/xxx.jpg`），供启动页与主页随机展示。
  List<String> backgroundImages;

  /// 侧边栏背景图相对键列表（如 `preferences/sidebar/xxx.jpg`）。
  List<String> sidebarImages;

  List<String> mottos;

  String nickname;
  String signature;

  /// 头像相对键；为 `null` 时回退到应用内置默认头像。
  String? avatarPath;

  AppSettings({
    required this.backgroundImages,
    required this.sidebarImages,
    required this.mottos,
    required this.nickname,
    required this.signature,
    this.avatarPath,
  });

  /// 返回修改后的副本；需将 [avatarPath] 显式置空时须传 `clearAvatar: true`。
  AppSettings copyWith({
    List<String>? backgroundImages,
    List<String>? sidebarImages,
    List<String>? mottos,
    String? nickname,
    String? signature,
    String? avatarPath,
    bool clearAvatar = false,
  }) {
    return AppSettings(
      backgroundImages: backgroundImages ?? this.backgroundImages,
      sidebarImages: sidebarImages ?? this.sidebarImages,
      mottos: mottos ?? this.mottos,
      nickname: nickname ?? this.nickname,
      signature: signature ?? this.signature,
      avatarPath: clearAvatar ? null : (avatarPath ?? this.avatarPath),
    );
  }

  /// 构造内置默认偏好设置，并作为缺省兜底与空白字段重置的统一真源。
  factory AppSettings.defaultValue() {
    return AppSettings(
      backgroundImages: [],
      sidebarImages: [],
      mottos: [defaultMotto],
      nickname: defaultNickname,
      signature: defaultSignature,
      avatarPath: null,
    );
  }

  factory AppSettings.fromJson(dynamic json) => _$AppSettingsFromJson(json);
  Map<String, dynamic> toJson() => _$AppSettingsToJson(this);
}

/// `SharedPreferencesWithCache` 单例包装，使启动阶段消费者可同步读取持久化配置。
///
/// 须在应用初始化早期调用 [initPrefs] 完成后再访问 [prefs]。
class PrefsService {
  static final PrefsService _instance = PrefsService._();
  PrefsService._();
  factory PrefsService() => _instance;

  late SharedPreferencesWithCache _prefs;
  SharedPreferencesWithCache get prefs => _prefs;

  /// 初始化内存缓存版偏好实例，供全应用后续同步读取。
  Future<void> initPrefs() async {
    _prefs = await SharedPreferencesWithCache.create(
      cacheOptions: const SharedPreferencesWithCacheOptions(),
    );
  }
}
