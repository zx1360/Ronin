// 个性化偏好传输辅助函数：负责偏好 JSON 打包、关联图片路径提取及远端备份恢复。

import 'package:torrid/core/services/personalization/personalization_service.dart';
import 'package:torrid/core/services/storage/prefs_service.dart';

/// 将当前本机个性化配置打包为备份接口所需的 JSON 字段映射（空头像以空串传输）。
Map<String, dynamic> packPreferences() {
  final settings = PersonalizationService().getSettings();
  return {
    'backgroundImages': settings.backgroundImages,
    'sidebarImages': settings.sidebarImages,
    'mottos': settings.mottos,
    'nickname': settings.nickname,
    'signature': settings.signature,
    'avatarPath': settings.avatarPath ?? '',
  };
}

/// 从偏好 JSON 载荷中收集全部引用的个性化图片相对路径（背景图、侧边栏图及非空头像）。
List<String> preferenceImagePaths(Map<String, dynamic> data) => [
  ...List<String>.from(data['backgroundImages'] as List? ?? []),
  ...List<String>.from(data['sidebarImages'] as List? ?? []),
  if ((data['avatarPath'] as String?)?.isNotEmpty == true)
    data['avatarPath'] as String,
];

/// 将远端偏好快照还原到本机配置（空串 `avatarPath` 归一化为 `null` 以回退默认头像）。
Future<void> restorePreferences(Map<String, dynamic> data) {
  final next = AppSettings.fromJson(data);
  if (next.avatarPath?.isEmpty == true) next.avatarPath = null;
  return PersonalizationService().restoreSettings(next);
}
