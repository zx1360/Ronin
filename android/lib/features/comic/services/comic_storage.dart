// 本地漫画文件系统管理：负责离线目录布局、`comic.json` 原子索引读写、磁盘重扫与安全删档。

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:torrid/core/services/io/io_service.dart';
import 'package:torrid/features/comic/models/chapter_info.dart';
import 'package:torrid/features/comic/models/comic_info.dart';
import 'package:torrid/features/comic/services/io_image_service.dart';

/// 离线下载漫画的相对目录（按漫画 ID 隔离，避免标题含非法字符或同名冲突）。
String comicDownloadPath(String id) => 'comics/.downloads/$id';

/// 原子写入 `comic.json` 索引，保存漫画与章节身份元数据。
///
/// 章节 `images` 置空不落盘，重扫本地目录时按磁盘图片文件实时重建路径与尺寸。
Future<void> writeComicIndex(
  Directory directory,
  ComicInfo comic,
  List<ChapterInfo> chapters,
) async {
  await IoService.writeAtomically(
    File(p.join(directory.path, 'comic.json')),
    utf8.encode(
      jsonEncode({
        'comic': comic.toJson(),
        'chapters': [
          for (final chapter in chapters) chapter.copyWith(images: []).toJson(),
        ],
      }),
    ),
  );
}

/// 枚举全部可扫描的本地漫画目录：包含 `comics/` 下手动导入目录与 `comics/.downloads/` 下已生成 `comic.json` 的下载目录。
Future<List<Directory>> localComicDirectories() async {
  final root = await IoService.offlineDirectory('comics');
  final directories = await root
      .list(followLinks: false)
      .where((entry) => entry is Directory)
      .cast<Directory>()
      .toList();
  final downloads = Directory(p.join(root.path, '.downloads'));
  final result = directories
      .where((dir) => dir.path != downloads.path)
      .toList();
  if (await downloads.exists()) {
    await for (final entry in downloads.list(followLinks: false)) {
      if (entry is Directory &&
          await File(p.join(entry.path, 'comic.json')).exists()) {
        result.add(entry);
      }
    }
  }
  return result;
}

/// 扫描单个本地漫画目录并重建 [ComicInfo] 与按章节号排序的 [ChapterInfo] 列表。
///
/// 存在 `comic.json` 时按章节目录名即 `chapter.id` 还原服务端章节元数据（对应下载目录结构）；
/// 否则视为手动导入目录，按 `dirName` 匹配既有章节记录。
Future<({ComicInfo comic, List<ChapterInfo> chapters})> scanLocalComic(
  Directory directory, {
  ComicInfo? existing,
  List<ChapterInfo> existingChapters = const [],
}) async {
  final index = File(p.join(directory.path, 'comic.json'));
  var known = {
    for (final chapter in existingChapters) chapter.dirName: chapter,
  };
  if (await index.exists()) {
    final data = jsonDecode(await index.readAsString()) as Map<String, dynamic>;
    existing ??= ComicInfo.fromJson(data['comic'] as Map<String, dynamic>);
    // 下载目录中子目录名使用 chapter.id，因此优先以 id 作为查找键。
    known = {
      for (final row in data['chapters'] as List)
        (row['id'] as String): ChapterInfo.fromJson(
          Map<String, dynamic>.from(row as Map),
        ),
    };
  }
  final comic =
      existing ??
      ComicInfo.newOne(
        comicName: p.basename(directory.path),
        coverImage: '',
        chapterCount: 0,
        imageCount: 0,
      );
  final chapters = <ChapterInfo>[];
  await for (final entry in directory.list(followLinks: false)) {
    if (entry is! Directory) continue;
    final name = p.basename(entry.path);
    final images = await scanImages(entry);
    final previous = known[name];
    chapters.add(
      previous != null
          ? previous.copyWith(images: images, imageCount: images.length)
          : ChapterInfo.newOne(
              comicId: comic.id,
              chapterIndex: getChapterIndex(name),
              dirName: name,
              images: images,
            ),
    );
  }
  chapters.sort((a, b) => a.chapterIndex.compareTo(b.chapterIndex));
  final images = chapters.expand((chapter) => chapter.images).toList();
  return (
    comic: comic.copyWith(
      coverImage: images.isEmpty ? '' : images.first['path'] as String,
      chapterCount: chapters.length,
      imageCount: images.length,
    ),
    chapters: chapters,
  );
}

/// 删除漫画对应的本地磁盘目录。
///
/// 固定清理 `comics/.downloads/<id>`；对于按标题命名的顶层目录，仅在名称合法、无同名其他漫画、
/// 且未被其他漫画章节图片引用时才递归删除，防止误删共享或越界路径。
Future<void> deleteComicFiles(
  ComicInfo comic,
  Iterable<ComicInfo> comics,
  Iterable<ChapterInfo> chapters,
) async {
  await IoService.deleteOfflineDirectory(comicDownloadPath(comic.id));
  if (comic.comicName.isEmpty ||
      comic.comicName == '.' ||
      comic.comicName == '..' ||
      RegExp(r'[\\/:\x00]').hasMatch(comic.comicName) ||
      comic.comicName == '.downloads' ||
      comics.any(
        (other) => other.id != comic.id && other.comicName == comic.comicName,
      )) {
    return;
  }
  final root = await IoService.offlineDirectory('comics');
  final legacy = Directory(IoService.safePath(root, comic.comicName));
  final shared = chapters
      .where((chapter) => chapter.comicId != comic.id)
      .expand((chapter) => chapter.images)
      .any((image) => p.isWithin(legacy.path, image['path'] as String));
  if (!shared && await legacy.exists()) {
    await legacy.delete(recursive: true);
  }
}

/// 从 `<序号>_<标题>` 格式的目录名中提取章节序号，无法解析时回退为 `0`。
int getChapterIndex(String name) => int.tryParse(name.split('_').first) ?? 0;

/// 从 `<序号>_<标题>` 格式的目录名中提取展示标题；不含下划线时返回原串。
String getChapterTitle(String name) => name.substring(name.indexOf('_') + 1);
