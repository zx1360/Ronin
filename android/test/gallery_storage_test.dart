// 画廊工作副本绑定图库 ID，待回传编辑与队列同库保存，确认前受保护。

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
  // 有待确认操作时禁止清缓存或换库，确认后解除限制。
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

  // 刷新须兼容本地未知标签，同哈希换 ID 时清理旧操作引用。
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

    // 待确认的备注优先于远端快照，确认后允许远端覆盖。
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

    // 镜像忽略本地尚无的标签 ID，避免外键失败。
    await gallery.updateMediaAssetsLocal(
      [asset('m-old', 'same-hash', message: '服务端备注')],
      preserveOperations: true,
      tagIdsByMedia: {
        'm-old': ['tag-a', 'unknown-server-tag'],
      },
    );
    expect((await gallery.getMediaAssetById('m-old'))!.message, '服务端备注');
    expect(await gallery.getTagIdsForMedia('m-old'), ['tag-a']);

    // 同哈希换 ID 时，仅裁剪涉及旧 ID 的已确认操作。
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
