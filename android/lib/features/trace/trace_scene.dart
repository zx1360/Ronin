// 时迹场景常量、软删除策略优先级及十六进制颜色规范化工具。

/// 新建场景与虚拟「其他」场景使用的默认十六进制色值。
const traceDefaultColor = '#547760';

/// 软删（`keep`）场景的历史记录在回顾页聚合归属的虚拟场景 ID（禁止作为真实场景 ID 落库）。
const traceOtherSceneId = 'trace:other';

/// 虚拟聚合场景的展示名称。
const traceOtherSceneName = '其他';

/// 场景与事项的软删除模式。
///
/// [keep] 保留关联历史会话（场景归入「其他」、事项脱离归属）；
/// [erase] 级联软删所有关联会话。
enum TraceDeletion {
  keep,
  erase;

  /// 同步合并时的单调优先级：`erase(2) > keep(1) > 未删除(0)`，高优先级不可被低优先级回退。
  static int priority(String? value) => switch (value) {
    'erase' => 2,
    'keep' => 1,
    _ => 0,
  };
}

final _legacyPreset = RegExp(r'^00000000-0000-4000-8000-00000000000[0-4]$');
final _hexColor = RegExp(r'^#?[0-9a-fA-F]{6}$');

/// 判断是否为内置预设场景的固定 ID；未曾使用且未修改（`version == 0`）时在目录中隐藏。
bool isTraceLegacyPreset(String id) => _legacyPreset.hasMatch(id);

/// 校验并规范化 6 位十六进制颜色文本为 `#RRGGBB` 大写形式；非法输入返回 `null`。
String? traceColorHex(String text) {
  final value = text.trim();
  if (!_hexColor.hasMatch(value)) return null;
  return (value.startsWith('#') ? value : '#$value').toUpperCase();
}

/// 将 24/32 位整型 RGB/ARGB 色值格式化为 `#RRGGBB` 大写十六进制字符串（忽略 Alpha 通道）。
String traceColorFromRgb(int rgb) =>
    '#${(rgb & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';
