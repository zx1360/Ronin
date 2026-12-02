// FileImageBuilder 组件测试：验证本机附件缺失占位与文件补齐后同路径重建自动显示图片。

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:torrid/core/widgets/file_img_builder/file_img_builder.dart';

void main() {
  testWidgets('补齐同路径的附件后，重建可显示图片', (tester) async {
    final support = Directory.systemTemp.createTempSync('torrid-file-image-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => support.path);
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      support.deleteSync(recursive: true);
    });

    Widget page() => MaterialApp(
      home: FileImageBuilder(relativeImagePath: 'img_storage/essay/test.png'),
    );

    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(finder, findsOneWidget);
    }

    await tester.pumpWidget(page());
    await waitFor(find.byIcon(Icons.task));

    final file = File('${support.path}/media/essay/test.png');
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aE2cAAAAASUVORK5CYII=',
      ),
    );
    await tester.pumpWidget(page());
    await waitFor(find.byType(Image));
  });
}
