// 应用入口：初始化 Flutter 绑定、锁定竖屏方向并挂载根 Riverpod 作用域。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:torrid/app/app.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 全应用锁定竖屏；横屏视频与图片旋转由媒体视图自行处理。
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

  // 关闭 Riverpod 默认失败重试，避免局域网离线或服务端拒绝时后台反复重发请求。
  runApp(ProviderScope(retry: (_, _) => null, child: const TorridApp()));
}
