// 标签浮层在媒体旋转前后均可完成首帧布局，旋转后拖拽仍能命中标签。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:torrid/features/gallery/models/tag.dart';
import 'package:torrid/features/gallery/providers/tag_providers.dart';
import 'package:torrid/features/gallery/widgets/tag_drag_overlay.dart';

/// 固定一组父子标签供浮层布局。
class _FakeTagTree extends TagTree {
  @override
  Stream<List<Tag>> build() async* {
    final now = DateTime(2026, 1, 1);
    yield [
      Tag(id: 'root', createdAt: now, updatedAt: now, name: '家人', fullPath: '家人'),
      Tag(
        id: 'child',
        createdAt: now,
        updatedAt: now,
        name: '小猫',
        parentId: 'root',
        fullPath: '家人/小猫',
        isFavorite: true,
      ),
    ];
  }
}

class _FakeCurrentMediaTags extends CurrentMediaTags {
  @override
  Stream<List<Tag>> build() => Stream.value(const []);
}

Widget _host(TagDragOverlay overlay) {
  return ProviderScope(
    overrides: [
      tagTreeProvider.overrideWith(_FakeTagTree.new),
      currentMediaTagsProvider.overrideWith(_FakeCurrentMediaTags.new),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: Stack(children: [Positioned.fill(child: overlay)]),
      ),
    ),
  );
}

void main() {
  // 覆盖未旋转和旋转 90°，避免首帧读取尚未布局的尺寸。
  for (final turns in [0, 1]) {
    testWidgets('媒体旋转 $turns 时浮层可正常展开并布局', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final key = GlobalKey<TagDragOverlayState>();
      await tester.pumpWidget(
        _host(TagDragOverlay(key: key, bottomInset: 96, quarterTurns: turns)),
      );
      await tester.pump();

      key.currentState!.openPinned();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('快速打标签'), findsOneWidget);
      expect(find.text('小猫'), findsWidgets);
    });
  }

  // 媒体旋转后，拖拽位置仍需换算到浮层坐标系。
  testWidgets('拖拽激活后命中标签行不报错（旋转 90°）', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final key = GlobalKey<TagDragOverlayState>();
    await tester.pumpWidget(
      _host(TagDragOverlay(key: key, bottomInset: 96, quarterTurns: 1)),
    );
    await tester.pump();

    key.currentState!.startDrag(const Offset(200, 780));
    key.currentState!.updateDrag(const Offset(120, 700));
    await tester.pump();
    expect(tester.takeException(), isNull);

    key.currentState!.updateDrag(const Offset(80, 400));
    await tester.pump();
    expect(tester.takeException(), isNull);

    await key.currentState!.endDrag(const Offset(80, 400));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
