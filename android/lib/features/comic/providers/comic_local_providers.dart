// 本地漫画只读状态 Provider：暴露按拼音排序的漫画目录、阅读偏好及章节列表流。

import 'package:pinyin/pinyin.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:torrid/features/comic/models/chapter_info.dart';
import 'package:torrid/features/comic/models/comic_info.dart';
import 'package:torrid/features/comic/models/comic_preference.dart';
import 'package:torrid/features/comic/services/comic_store.dart';

part 'comic_local_providers.g.dart';

/// 监听本地漫画目录流并按漫画名拼音不区分大小写升序排列。
@riverpod
Stream<List<ComicInfo>> localComics(Ref ref) => ref
    .watch(comicStoreProvider)
    .watchComics()
    .map(
      (items) => items
        ..sort(
          (a, b) => PinyinHelper.getPinyin(a.comicName).toLowerCase().compareTo(
            PinyinHelper.getPinyin(b.comicName).toLowerCase(),
          ),
        ),
    );

/// 以同步列表形式读取本地漫画目录；加载中返回空列表，出错时向上抛给调用方。
@riverpod
List<ComicInfo> comicInfos(Ref ref) {
  final comics = ref.watch(localComicsProvider);
  if (comics.hasError) throw comics.error!;
  return comics.value ?? [];
}

/// 监听指定漫画的本机阅读进度与阅读模式流。
@riverpod
Stream<ComicPreference> comicProgress(Ref ref, String comicId) =>
    ref.watch(comicStoreProvider).watchProgress(comicId);

/// 同步读取指定漫画的阅读偏好；尚未加载完成时回退到默认 [ComicPreference]。
@riverpod
ComicPreference comicPrefWithComicId(Ref ref, {required String comicId}) =>
    ref.watch(comicProgressProvider(comicId)).value ??
    ComicPreference(comicId: comicId);

/// 监听指定本地漫画的章节列表流。
@riverpod
Stream<List<ChapterInfo>> chaptersWithComicId(
  Ref ref, {
  required String comicId,
}) => ref.watch(comicStoreProvider).watchChapters(comicId);
