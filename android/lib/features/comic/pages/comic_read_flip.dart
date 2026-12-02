// 翻页式漫画阅读页：基于 PhotoViewGallery 实现缩放翻页、左右点击热区、邻页预加载与单页导出。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:torrid/core/widgets/async_value_widget/async_value_widget.dart';

import 'package:torrid/features/comic/models/chapter_info.dart';
import 'package:torrid/features/comic/models/comic_info.dart';
import 'package:torrid/features/comic/providers/notifier_provider.dart';
import 'package:torrid/features/comic/providers/online_status_provider.dart';
import 'package:torrid/core/services/storage/public_storage_service.dart';
import 'package:torrid/features/comic/widgets/comic_browse/bottom_bar.dart';
import 'package:torrid/features/comic/widgets/comic_browse/top_bar.dart';
import 'package:torrid/core/services/debug/logging_service.dart';
import 'package:torrid/core/modals/snack_bar.dart';
import 'package:torrid/features/comic/common/controls_auto_hide_mixin.dart';
import 'package:torrid/features/comic/common/reader_utils.dart';
import 'package:torrid/providers/api_client/api_client_provider.dart';

/// 翻页阅读模式页面，支持本地离线与在线章节阅读及当前页保存到系统公共目录。
class ComicReadPage extends ConsumerStatefulWidget {
  final ComicInfo comicInfo;
  final List<ChapterInfo> chapters;
  final int chapterIndex;
  final bool isLocal;

  const ComicReadPage({
    super.key,
    required this.comicInfo,
    required this.chapters,
    required this.chapterIndex,
    required this.isLocal,
  });

  @override
  ConsumerState<ComicReadPage> createState() => _ComicReadPageState();
}

class _ComicReadPageState extends ConsumerState<ComicReadPage>
    with ControlsAutoHideMixin<ComicReadPage> {
  late final List<ChapterInfo> chapters = widget.chapters;
  late int chapterIndex = widget.chapterIndex;
  ChapterInfo get currentChapter => chapters[chapterIndex];
  late List<Map<String, dynamic>> images = currentChapter.images;
  late int imageCount = effectiveImageCount(currentChapter);
  int _currentImageIndex = 0;
  final PageController _pageController = PageController();
  bool _isSaving = false;
  final Duration switchImgDuration = const Duration(milliseconds: 300);

  @override
  void initState() {
    super.initState();
    _recordChapter();
  }

  void _recordChapter() {
    ref
        .read(comicServiceProvider.notifier)
        .modifyComicPref(
          comicId: widget.comicInfo.id,
          chapterIndex: chapterIndex,
        );
    initializeControlsTimer();
  }

  @override
  void dispose() {
    _pageController.dispose();
    // 退出时恢复系统UI
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _prevImage() {
    if (_currentImageIndex > 0) {
      _pageController.previousPage(
        duration: switchImgDuration,
        curve: Curves.easeInOut,
      );
    } else {
      _prevChapter();
    }
  }

  void _nextImage() {
    if (_currentImageIndex < images.length - 1) {
      _pageController.nextPage(
        duration: switchImgDuration,
        curve: Curves.easeInOut,
      );
    } else {
      _nextChapter();
    }
  }

  void _prevChapter() => _changeChapter(chapterIndex - 1);
  void _nextChapter() => _changeChapter(chapterIndex + 1);

  void _changeChapter(int index) {
    if (index < 0 || index >= chapters.length) return;
    setState(() {
      chapterIndex = index;
      _currentImageIndex = 0;
      images = currentChapter.images;
      imageCount = effectiveImageCount(currentChapter);
    });
    _recordChapter();
    if (_pageController.hasClients) {
      _pageController.animateToPage(
        0,
        duration: switchImgDuration,
        curve: Curves.easeInOut,
      );
    }
  }

  Future<void> _saveThisImage() async {
    if (_isSaving || images.isEmpty) return;

    setState(() {
      _isSaving = true;
    });

    try {
      final image = images[_currentImageIndex];
      final imagePath = image['path']?.toString() ?? '';
      if (imagePath.isEmpty) {
        throw Exception('图片路径为空');
      }

      final extName = path.extension(imagePath).replaceFirst('.', '');
      final safeExt = extName.isEmpty ? 'png' : extName;
      final fileName =
          "${widget.comicInfo.comicName}_"
          "第${currentChapter.chapterIndex}章_"
          "第${_currentImageIndex + 1}页."
          "$safeExt";

      final SavedMedia? saved;
      if (widget.isLocal) {
        final sourceFile = File(imagePath);
        if (!await sourceFile.exists()) {
          throw Exception('图片文件不存在');
        }
        saved = await PublicStorageService.copyFile(
          subDir: PublicStorageService.dirComic,
          sourceFilePath: sourceFile.path,
          fileName: fileName,
        );
      } else {
        final bytes = await loadComicImageBytes(
          image,
          isLocal: false,
          apiClient: ref.read(apiClientManagerProvider),
        );
        saved = await PublicStorageService.saveBytes(
          subDir: PublicStorageService.dirComic,
          fileName: fileName,
          bytes: bytes,
        );
      }

      if (!mounted) return;
      if (saved != null) {
        displaySnackBar(context, "图片已保存: $fileName");
      } else {
        displaySnackBar(context, '保存失败');
      }
    } catch (e) {
      if (mounted) {
        displaySnackBar(context, "保存失败: ${e.toString()}");
      }
      AppLogger().error("保存图片错误: $e");
    } finally {
      if (mounted) {
        setState(() {
          _isSaving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // 在线章节列表不含页明细，images 为空时按需拉取远端章节图片列表；本地空章节不发远端请求。
    AsyncValue<List<Map<String, dynamic>>> imagesAsync;
    if (images.isEmpty && !widget.isLocal) {
      imagesAsync = ref.watch(
        onlineImagesWithChapterIdProvider(chapterId: currentChapter.id),
      );
    } else {
      imagesAsync = AsyncValue.data(images);
    }

    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        onTap: handleTapToggle,
        child: Stack(
          children: [
            AsyncValueWidget(
              asyncValue: imagesAsync,
              dataBuilder: (data) {
                images = data;
                return _buildGallery();
              },
            ),

            // 左右 1/4 宽度作为单击翻页热区，中间区域留给控制栏显隐切换。
            ...[
              Positioned(
                top: 0,
                bottom: 0,
                left: 0,
                width: MediaQuery.of(context).size.width / 4,
                child: GestureDetector(
                  onTap: _prevImage,
                  behavior: HitTestBehavior.translucent,
                ),
              ),
              Positioned(
                top: 0,
                bottom: 0,
                right: 0,
                width: MediaQuery.of(context).size.width / 4,
                child: GestureDetector(
                  onTap: _nextImage,
                  behavior: HitTestBehavior.translucent,
                ),
              ),
            ],

            if (showControls)
              TopControlBar(
                comicName: widget.comicInfo.comicName,
                chapterName: currentChapter.dirName,
                currentNum: _currentImageIndex,
                totalNum: imageCount,
                saveFunc: () => _saveThisImage(),
                isMerging: _isSaving,
              ),

            if (showControls)
              BottomControlBar(
                prevFunc: _prevChapter,
                nextFunc: _nextChapter,
                slideVal: sliderValue(_currentImageIndex, imageCount),
                onSlideFunc: (value) {
                  if (images.isNotEmpty) {
                    _pageController.jumpToPage(
                      (value * (images.length - 1)).round(),
                    );
                  }
                },
                onSlideStart: cancelControlsTimer,
                onSlideEnd: resetControlsTimer,
              ),
          ],
        ),
      ),
    );
  }

  /// 预加载当前页前后各 1 张图片以减少翻页闪烁。
  void _precacheAdjacentImages(int currentIndex) {
    final indicesToPrecache = [currentIndex - 1, currentIndex + 1];
    for (final i in indicesToPrecache) {
      if (i >= 0 && i < images.length) {
        final imageProvider = resolveImageProvider(
          images[i],
          widget.isLocal,
          ref,
        );
        precacheImage(imageProvider, context);
      }
    }
  }

  Widget _buildGallery() {
    if (images.isEmpty) {
      return const Center(
        child: Text('该章节没有找到图片', style: TextStyle(color: Colors.white)),
      );
    }

    return PhotoViewGallery.builder(
      key: ValueKey(
        'comic_gallery_${currentChapter.id}_${currentChapter.chapterIndex}',
      ),
      itemCount: images.length,
      builder: (context, index) {
        final ImageProvider imageProvider = resolveImageProvider(
          images[index],
          widget.isLocal,
          ref,
        );
        return PhotoViewGalleryPageOptions(
          imageProvider: imageProvider,
          minScale: PhotoViewComputedScale.contained,
          maxScale: PhotoViewComputedScale.covered * 2,
          tightMode: true,
        );
      },
      scrollPhysics: const ClampingScrollPhysics(),
      backgroundDecoration: const BoxDecoration(color: Colors.black),

      onPageChanged: (index) {
        setState(() {
          _currentImageIndex = index;
        });
        _precacheAdjacentImages(index);
      },
      pageController: _pageController,
    );
  }
}
