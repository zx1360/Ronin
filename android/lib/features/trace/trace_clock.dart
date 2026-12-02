// 时迹计时时钟读取与时长计算：通过原生通道获取启动代际与单调时钟，抵抗系统墙钟跳变。

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:torrid/core/services/storage/app_database.dart';

/// 一次原生时钟采样结果。
///
/// Android 端经 `torrid/trace_clock` 通道返回 `bootKey`（设备 UUID + `BOOT_COUNT`）、
/// `elapsedMs`（`SystemClock.elapsedRealtime`，含休眠的单调开机时长）与 `wallMs`（系统墙钟）。
/// 当通道不可用时仅包含 `wallMs`，此时时长退化为墙钟估算。
class TraceClock {
  const TraceClock({required this.wallMs, this.bootKey, this.elapsedMs});

  static const _channel = MethodChannel('torrid/trace_clock');

  final int wallMs;
  final String? bootKey;
  final int? elapsedMs;

  /// 读取当前原生时钟快照；测试环境或原生通道异常时降级为仅含系统墙钟的样本。
  static Future<TraceClock> read() async {
    try {
      final value = await _channel.invokeMapMethod<String, Object?>('read');
      if (value != null) {
        return TraceClock(
          wallMs: value['wallMs'] as int,
          bootKey: value['bootKey'] as String?,
          elapsedMs: value['elapsedMs'] as int,
        );
      }
    } on MissingPluginException {
      // 非 Android 测试环境无原生实现，降级使用墙钟。
    } on PlatformException {
      // 原生时钟读取失败时仍允许用户确认与修正计时记录。
    }
    return TraceClock(wallMs: DateTime.now().millisecondsSinceEpoch);
  }

  /// 判断当前时钟样本是否与 [session] 的本机单调锚点处于同设备、同开机周期且未发生回退。
  bool matches(TraceSession session) =>
      bootKey != null &&
      bootKey == session.bootKey &&
      elapsedMs != null &&
      session.anchorElapsedMs != null &&
      elapsedMs! >= session.anchorElapsedMs!;

  /// 计算进行中 [session] 截至当前样本的累计耗时（毫秒）。
  ///
  /// 锚点匹配时按单调时钟增量累加，不受系统改时影响；
  /// 跨开机、备份导入无锚点或原生时钟不可用时，回退至墙钟差值估算并保证不倒退。
  int durationMs(TraceSession session) {
    if (matches(session)) {
      return (session.anchorDurationMs ?? 0) +
          elapsedMs! -
          session.anchorElapsedMs!;
    }
    final anchorWall = session.anchorWallMs;
    final previous = session.anchorDurationMs ?? 0;
    return anchorWall == null
        ? math.max(previous, wallMs - session.startedMs)
        : previous + math.max(0, wallMs - anchorWall);
  }
}
