// 画廊本机 Drift 存储集成测试：验证图库绑定、回传队列同库持久化、确认前禁止清理/换库及确认后清理闭环。

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:torrid/core/services/storage/app_database.dart';
import 'package:torrid/features/gallery/models/batch_data.dart';
import 'package:torrid/features/gallery/models/media_asset.dart';
import 'package:torrid/features/gallery/models/media_tag_link.dart';
import 'package:torrid/features/gallery/models/tag.dart';
import 'package:torrid/features/gallery/services/gallery_api_service.dart';
import 'package:torrid/features/gallery/services/gallery_database_service.dart';

void main() {
  test('Gallery 回传队列和工作副本同库保存，确认前不可清理或换库', () async {
    final dir = await Directory.systemTemp.createTemp('torrid-gallery-');
    final file = File('${dir.path}/test.sqlite');
    var db = AppDatabase(NativeDatabase.createInBackground(file));
    addTearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });
    var gallery = GalleryDatabaseService(db);
    final date = DateTime.utc(2026, 3, 1);
    MediaAsset asset(String id, int order, {String? groupId}) => MediaAsset(
      id: id,
      createdAt: date,
      updatedAt: date,
      capturedAt: date.add(Duration(seconds: order)),
      filePath: '$id.jpg',
      hash: id,
      groupId: groupId,
    );
    final batch = BatchData(
      medias: [
        asset('first', 0),
        asset('lead', 1),
        asset('member', 2, groupId: 'lead'),
      ],
      tags: [
        Tag(
          id: 'tag',
          createdAt: date,
          updatedAt: date,
          name: '标签',
          fullPath: '标签',
        ),
      ],
      links: [MediaTagLink(mediaId: 'member', tagId: 'tag')],
    );
    await gallery.bindLibrary('one');
    await gallery.storeBatch(batch);
    await expectLater(
      gallery.recordOperation('tags', {
        'media_id': 'member',
        'tag_ids': ['missing'],
      }),
      throwsA(anything),
    );
    expect(await gallery.operations(), isEmpty);
    expect(await gallery.getTagIdsForMedia('member'), ['tag']);
    final local = (await gallery.getMediaAssetById('lead'))!;
    expect(
      Uri.parse(galleryMediaPath(local, 'file')).queryParameters['library_id'],
      'one',
    );
    expect(local.toJson().containsKey('local_library_id'), isFalse);

    final op = await gallery.recordOperation('patch', {
      'media_ids': ['lead'],
      'is_deleted': true,
    });
    expect(await gallery.watchProcessedStats().first, (
      mediaCount: 2,
      deletedCount: 1,
    ));
    expect((await gallery.getMediaAssetById('member'))!.isDeleted, isTrue);
    await expectLater(gallery.bindLibrary('two'), throwsStateError);
    await expectLater(
      gallery.deleteProcessedData(['lead', 'member']),
      throwsStateError,
    );
    await db.close();

    db = AppDatabase(NativeDatabase.createInBackground(file));
    gallery = GalleryDatabaseService(db);
    expect(await gallery.libraryId(), 'one');
    expect((await gallery.operations(pendingOnly: true)).single.seq, op.seq);
    expect((await gallery.getMediaAssetById('lead'))!.isDeleted, isTrue);
    await gallery.acknowledge(op.seq);
    final ids = (await gallery.getProcessedAssets())
        .map((asset) => asset.id)
        .toList();
    final processed = await gallery.recordOperation('processed', {
      'media_ids': ids,
      'request_id': 'test',
    });
    await expectLater(gallery.deleteProcessedData(ids), throwsStateError);
    expect((await gallery.operations()).last.body['request_id'], 'test');
    await gallery.deleteProcessedData(ids, confirmedSequence: processed.seq);
    expect(await gallery.operations(), isEmpty);
    expect(await gallery.getMediaAssets(), isEmpty);
    expect(await gallery.watchMediaIdsWithTags().first, isEmpty);

    await gallery.clearAllData();
    await gallery.bindLibrary('two');
    expect(await gallery.watchCurrentIndex().first, 0);
  });

  test('已确认操作不阻塞缓存刷新，备注自动 trim，未知标签不触发外键异常，换 ID 裁剪历史操作', () async {
    final dir = await Directory.systemTemp.createTemp('torrid-gallery-fix-');
    final file = File('${dir.path}/test.sqlite');
    final db = AppDatabase(NativeDatabase.createInBackground(file));
    addTearDown(() async {
      await db.close();
      await dir.delete(recursive: true);
    });
    final gallery = GalleryDatabaseService(db);
    final date = DateTime.utc(2026, 3, 1);
    MediaAsset asset(String id, String hash, {String? message}) => MediaAsset(
      id: id,
      createdAt: date,
      updatedAt: date,
      capturedAt: date,
      filePath: '$id.jpg',
      hash: hash,
      message: message,
    );
    final tagA = Tag(
      id: 'tag-a',
      createdAt: date,
      updatedAt: date,
      name: '风景',
      fullPath: '风景',
    );
    final tagB = Tag(
      id: 'tag-b',
      createdAt: date,
      updatedAt: date,
      name: '旅行',
      fullPath: '旅行',
    );

    await gallery.bindLibrary('lib-1');
    await gallery.storeBatch(
      BatchData(medias: [asset('m-old', 'same-hash')], tags: [tagA], links: []),
    );

    // 1. 离线备注自动 trim，与服务端口径一致；未确认时 preserveOperations 阻止覆盖，确认后放行。
    final op = await gallery.recordOperation('patch', {
      'media_ids': ['m-old'],
      'message': '  海边日落  ',
    });
    expect((await gallery.getMediaAssetById('m-old'))!.message, '海边日落');

    await gallery.syncTagsCache([tagA, tagB], preserveOperations: true);
    expect((await gallery.getAllTags()).map((t) => t.id), ['tag-a']);

    await gallery.acknowledge(op.seq);
    await gallery.syncTagsCache([tagA, tagB], preserveOperations: true);
    expect(
      (await gallery.getAllTags()).map((t) => t.id).toSet(),
      {'tag-a', 'tag-b'},
    );

    // 2. 在线镜像回写包含本地尚无的标签 ID 时自动忽略，不触发 SQLite 外键失败。
    await gallery.updateMediaAssetsLocal(
      [asset('m-old', 'same-hash', message: '服务端备注')],
      preserveOperations: true,
      tagIdsByMedia: {
        'm-old': ['tag-a', 'unknown-server-tag'],
      },
    );
    expect((await gallery.getMediaAssetById('m-old'))!.message, '服务端备注');
    expect(await gallery.getTagIdsForMedia('m-old'), ['tag-a']);

    // 3. 同哈希换 ID 时裁剪仅涉及旧 ID 的已确认操作，避免悬空引用。
    final replaced = await gallery.storeBatch(
      BatchData(
        medias: [asset('m-new', 'same-hash')],
        tags: [tagA, tagB],
        links: [],
      ),
    );
    expect(replaced.map((a) => a.id), ['m-old']);
    expect(await gallery.operations(), isEmpty);
  });
}
