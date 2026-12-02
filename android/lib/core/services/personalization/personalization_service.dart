// 个性化偏好服务：基于 SharedPreferences 持久化用户资料与主题图片索引，并串行化偏好与图片文件的协同读写。

import 'dart:convert';
import 'dart:math';

import 'package:path/path.dart' as path;
import 'package:torrid/core/services/debug/logging_service.dart';
import 'package:torrid/core/services/io/io_service.dart';
import 'package:torrid/core/services/storage/prefs_service.dart';
import 'package:torrid/core/utils/util.dart';

/// 个性化图片分类，枚举名直接作为 `preferences/<type>/` 下的子目录名。
enum PersonalizationImageType { background, sidebar, avatar }

/// 管理背景图、侧边栏图、头像、格言与个人资料的单例服务。
///
/// 所有写操作通过内部串行队列执行，保证 SharedPreferences 索引与本机图片文件按顺序协同更新并在失败时回滚。
class PersonalizationService {
  static final PersonalizationService _instance = PersonalizationService._();
  PersonalizationService._();
  factory PersonalizationService() => _instance;

  static const _prefsKey = 'preferences';
  final Random _random = Random();
  Future<void> _pending = Future.value();

  /// 同步读取当前偏好设置；未初始化或 JSON 损坏时回退到 [AppSettings.defaultValue]。
  AppSettings getSettings() {
    final raw = PrefsService().prefs.getString(_prefsKey);
    if (raw == null || raw.isEmpty) return AppSettings.defaultValue();
    try {
      return AppSettings.fromJson(jsonDecode(raw));
    } catch (error) {
      AppLogger().error('解析偏好设置失败: $error');
      return AppSettings.defaultValue();
    }
  }

  /// 整体覆盖持久化偏好，供远端偏好备份恢复流程调用。
  Future<void> restoreSettings(AppSettings settings) =>
      _enqueue(() => _write(settings));

  // 串行化全部写入任务，并吞掉链尾错误以免单次失败阻断后续排队写入。
  Future<T> _enqueue<T>(Future<T> Function() action) {
    final result = _pending.then((_) => action());
    _pending = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  // 写偏好失败时恢复旧 JSON 并执行 onRollback（如清理刚落盘的图片），防止索引与磁盘脱节。
  Future<void> _write(
    AppSettings settings, {
    Future<void> Function()? onRollback,
  }) async {
    final prefs = PrefsService().prefs;
    final previous = prefs.getString(_prefsKey);
    try {
      await prefs.setString(_prefsKey, jsonEncode(settings.toJson()));
    } catch (error) {
      if (previous == null) {
        await prefs.remove(_prefsKey);
      } else {
        await prefs.setString(_prefsKey, previous);
      }
      await onRollback?.call();
      rethrow;
    }
  }

  Future<void> _update(AppSettings Function(AppSettings) change) =>
      _enqueue(() => _write(change(getSettings())));

  Future<void> _deleteUnused(String? key) async {
    if (key == null) return;
    try {
      await IoService.deleteUserFile(key);
    } catch (error) {
      AppLogger().warning('清理未使用的个性化图片失败: $error');
    }
  }

  // 先原子落盘再写偏好索引；索引写入失败则回滚删新图，替换头像成功后才清理旧头像。
  Future<bool> _saveImage(
    PersonalizationImageType type,
    List<int> bytes,
    String fileName,
  ) => _enqueue(() async {
    String? key;
    try {
      if (bytes.isEmpty) throw const FormatException('图片文件为空');
      final extension = path.extension(fileName).toLowerCase();
      key =
          'preferences/${type.name}/${generateId()}${extension.isEmpty ? '.jpg' : extension}';
      await IoService.writeAtomically(await IoService.userFile(key), bytes);
      final settings = getSettings();
      final updated = switch (type) {
        PersonalizationImageType.background => settings.copyWith(
          backgroundImages: [...settings.backgroundImages, key],
        ),
        PersonalizationImageType.sidebar => settings.copyWith(
          sidebarImages: [...settings.sidebarImages, key],
        ),
        PersonalizationImageType.avatar => settings.copyWith(avatarPath: key),
      };
      await _write(updated, onRollback: () => _deleteUnused(key));
      if (type == PersonalizationImageType.avatar) {
        await _deleteUnused(settings.avatarPath);
      }
      return true;
    } catch (error) {
      AppLogger().error('保存个性化图片失败: $error');
      return false;
    }
  });

  // 先从列表索引移除再删磁盘文件，避免偏好中残留失效路径。
  Future<bool> _removeImage(
    String key,
    AppSettings Function(AppSettings settings) remove,
  ) => _enqueue(() async {
    try {
      await _write(remove(getSettings()));
      await _deleteUnused(key);
      return true;
    } catch (error) {
      AppLogger().error('删除个性化图片失败: $error');
      return false;
    }
  });

  String? _choose(List<String> items) =>
      items.isEmpty ? null : items[_random.nextInt(items.length)];

  String? getRandomBackgroundImage() => _choose(getSettings().backgroundImages);
  String? getRandomSidebarImage() => _choose(getSettings().sidebarImages);
  String getRandomMotto() =>
      _choose(getSettings().mottos) ?? AppSettings.defaultMotto;

  Future<bool> addBackgroundImage(List<int> bytes, String name) =>
      _saveImage(PersonalizationImageType.background, bytes, name);

  Future<bool> addSidebarImage(List<int> bytes, String name) =>
      _saveImage(PersonalizationImageType.sidebar, bytes, name);

  Future<bool> updateAvatar(List<int> bytes, String name) =>
      _saveImage(PersonalizationImageType.avatar, bytes, name);

  Future<bool> removeBackgroundImage(String key) => _removeImage(
    key,
    (settings) => settings.copyWith(
      backgroundImages: settings.backgroundImages
          .where((item) => item != key)
          .toList(),
    ),
  );

  Future<bool> removeSidebarImage(String key) => _removeImage(
    key,
    (settings) => settings.copyWith(
      sidebarImages: settings.sidebarImages
          .where((item) => item != key)
          .toList(),
    ),
  );

  /// 清除当前头像引用并清理对应本机文件（在队列内读取当时路径以防并发替换误删）。
  Future<void> clearAvatar() => _enqueue(() async {
    final settings = getSettings();
    await _write(settings.copyWith(clearAvatar: true));
    await _deleteUnused(settings.avatarPath);
  });

  Future<void> addMotto(String motto) => _update(
    (settings) => motto.trim().isEmpty
        ? settings
        : settings.copyWith(mottos: [...settings.mottos, motto.trim()]),
  );

  Future<void> updateMotto(int index, String motto) => _update((settings) {
    if (index < 0 || index >= settings.mottos.length || motto.trim().isEmpty) {
      return settings;
    }
    final mottos = List<String>.of(settings.mottos);
    mottos[index] = motto.trim();
    return settings.copyWith(mottos: mottos);
  });

  /// 删除指定格言；列表清空时自动回填 [AppSettings.defaultMotto] 保证至少保留一条展示文案。
  Future<void> removeMotto(int index) => _update((settings) {
    if (index < 0 || index >= settings.mottos.length) return settings;
    final mottos = List<String>.of(settings.mottos)..removeAt(index);
    return settings.copyWith(
      mottos: mottos.isEmpty ? [AppSettings.defaultMotto] : mottos,
    );
  });

  /// 更新昵称；纯空白输入会重置为 [AppSettings.defaultNickname]。
  Future<void> updateNickname(String name) => _update(
    (settings) => settings.copyWith(
      nickname: name.trim().isEmpty ? AppSettings.defaultNickname : name.trim(),
    ),
  );

  /// 更新个性签名；纯空白输入会重置为 [AppSettings.defaultSignature]。
  Future<void> updateSignature(String signature) => _update(
    (settings) => settings.copyWith(
      signature: signature.trim().isEmpty
          ? AppSettings.defaultSignature
          : signature.trim(),
    ),
  );
}
