// 背景图片设置页：通过双 Tab 管理主页背景与侧边栏背景图库，支持多图导入与确认删除。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;

import 'package:torrid/app/theme/theme_book.dart';
import 'package:torrid/core/constants/spacing.dart';
import 'package:torrid/core/modals/confirm_modal.dart';
import 'package:torrid/core/modals/snack_bar.dart';
import 'package:torrid/core/utils/util.dart';
import 'package:torrid/providers/personalization/personalization_providers.dart';

/// 本页管理的两种背景图分组（仅覆盖主页与侧边栏双 Tab，区别于含头像的 `PersonalizationImageType`）。
enum ImageCategory { background, sidebar }

/// 主页与侧边栏背景图片管理页面。
class BackgroundSettingPage extends ConsumerStatefulWidget {
  const BackgroundSettingPage({super.key});

  @override
  ConsumerState<BackgroundSettingPage> createState() =>
      _BackgroundSettingPageState();
}

class _BackgroundSettingPageState extends ConsumerState<BackgroundSettingPage>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final ImagePicker _picker = ImagePicker();
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('背景图片设置'),
        bottom: AppTheme.appBarTabs(
          colorScheme,
          controller: _tabController,
          tabs: const [
            Tab(text: '主页背景'),
            Tab(text: '侧边栏背景'),
          ],
        ),
      ),
      body: Stack(
        children: [
          TabBarView(
            controller: _tabController,
            children: [
              _buildImageGrid(ImageCategory.background),
              _buildImageGrid(ImageCategory.sidebar),
            ],
          ),
          if (_isLoading)
            Container(
              color: Colors.black26,
              child: const Center(child: CircularProgressIndicator()),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _isLoading ? null : _pickAndAddImage,
        child: const Icon(Icons.add_photo_alternate),
      ),
    );
  }

  Widget _buildImageGrid(ImageCategory category) {
    final imagesAsync = category == ImageCategory.background
        ? ref.watch(backgroundImagesProvider)
        : ref.watch(sidebarImagesProvider);

    final settings = ref.watch(appSettingsProvider);
    final paths = category == ImageCategory.background
        ? settings.backgroundImages
        : settings.sidebarImages;

    return imagesAsync.when(
      skipLoadingOnRefresh: false,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, stack) => Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 48, color: Colors.red),
            const SizedBox(height: AppSpacing.sm),
            Text('加载失败: $error'),
          ],
        ),
      ),
      data: (files) {
        String? pathFor(File file) {
          final base = p.basename(file.path);
          for (final path in paths) {
            if (p.basename(path) == base) return path;
          }
          return null;
        }
        final paired = <(File, String)>[
          for (final file in files)
            if (pathFor(file) case final rel?) (file, rel),
        ];
        if (paired.isEmpty) {
          return _buildEmptyState(category);
        }

        if (paired.length == 1) {
          return _buildSingleImage(paired.first.$1, paired.first.$2, category);
        }

        return GridView.builder(
          padding: const EdgeInsets.all(AppSpacing.md),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: AppSpacing.sm,
            mainAxisSpacing: AppSpacing.sm,
            childAspectRatio: 0.75,
          ),
          itemCount: paired.length,
          itemBuilder: (context, index) {
            final (file, relativePath) = paired[index];
            return _buildImageCard(file, relativePath, category);
          },
        );
      },
    );
  }

  Widget _buildEmptyState(ImageCategory category) {
    final title = category == ImageCategory.background ? '主页背景' : '侧边栏背景';
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.image_outlined, size: 80, color: AppTheme.outline),
          const SizedBox(height: AppSpacing.md),
          Text(
            '暂无$title图片',
            style: TextStyle(fontSize: 16, color: AppTheme.onSurfaceVariant),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '点击右下角按钮添加图片',
            style: TextStyle(fontSize: 14, color: AppTheme.onSurfaceVariant),
          ),
          const SizedBox(height: AppSpacing.lg),
          OutlinedButton.icon(
            onPressed: _pickAndAddImage,
            icon: const Icon(Icons.add),
            label: const Text('添加图片'),
          ),
        ],
      ),
    );
  }

  Widget _buildSingleImage(
    File file,
    String relativePath,
    ImageCategory category,
  ) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Image.file(
                    file,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(
                      color: AppTheme.surfaceContainerHighest,
                      child: const Icon(Icons.broken_image, size: 48),
                    ),
                  ),
                  Positioned(
                    top: AppSpacing.sm,
                    right: AppSpacing.sm,
                    child: _buildDeleteButton(relativePath, category),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            '当前使用此图片作为背景',
            style: TextStyle(color: AppTheme.onSurfaceVariant, fontSize: 14),
          ),
        ],
      ),
    );
  }

  Widget _buildImageCard(
    File file,
    String relativePath,
    ImageCategory category,
  ) {
    return Card(
      clipBehavior: Clip.antiAlias,
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Image.file(
            file,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => Container(
              color: AppTheme.surfaceContainerHighest,
              child: const Icon(Icons.broken_image, size: 48),
            ),
          ),
          Positioned(
            top: AppSpacing.xs,
            right: AppSpacing.xs,
            child: _buildDeleteButton(relativePath, category),
          ),
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: Container(
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.black.withAlpha(150)],
                ),
              ),
              child: Text(
                p.basename(file.path),
                style: const TextStyle(color: Colors.white, fontSize: 12),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDeleteButton(String relativePath, ImageCategory category) {
    return Material(
      color: Colors.black45,
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _confirmDelete(relativePath, category),
        child: const Padding(
          padding: EdgeInsets.all(6),
          child: Icon(Icons.delete_outline, color: Colors.white, size: 20),
        ),
      ),
    );
  }

  Future<void> _pickAndAddImage() async {
    final category = _tabController.index == 0
        ? ImageCategory.background
        : ImageCategory.sidebar;

    try {
      final List<XFile> pickedList = await _picker.pickMultiImage(
        maxWidth: 1920,
        maxHeight: 1920,
        imageQuality: 85,
      );

      if (pickedList.isEmpty || !mounted) return;

      setState(() => _isLoading = true);

      final notifier = ref.read(appSettingsProvider.notifier);
      int successCount = 0;
      int failCount = 0;

      for (final picked in pickedList) {
        final bytes = await picked.readAsBytes();
        final ext = p.extension(picked.path).toLowerCase();
        final fileName = '${generateId()}$ext';

        bool success;
        if (category == ImageCategory.background) {
          success = await notifier.addBackgroundImage(bytes, fileName);
        } else {
          success = await notifier.addSidebarImage(bytes, fileName);
        }

        if (success) {
          successCount++;
        } else {
          failCount++;
        }
      }

      if (mounted) {
        setState(() => _isLoading = false);
        final message = failCount == 0
            ? '成功添加 $successCount 张图片'
            : successCount == 0
            ? '图片添加失败'
            : '添加 $successCount 张成功，$failCount 张失败';
        displaySnackBar(context, message);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        displaySnackBar(context, '操作失败: $e');
      }
    }
  }

  Future<void> _confirmDelete(
    String relativePath,
    ImageCategory category,
  ) async {
    final confirmed = await showConfirmDialog(
      context: context,
      title: '确认删除',
      content: '确定要删除这张图片吗？',
      confirmText: '删除',
      danger: true,
    );
    if (!confirmed || !mounted) return;

    setState(() => _isLoading = true);
    final notifier = ref.read(appSettingsProvider.notifier);
    final success = category == ImageCategory.background
        ? await notifier.removeBackgroundImage(relativePath)
        : await notifier.removeSidebarImage(relativePath);

    if (mounted) {
      setState(() => _isLoading = false);
      displaySnackBar(context, success ? '删除成功' : '删除失败');
    }
  }
}
