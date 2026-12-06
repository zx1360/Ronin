// 首页与启动页背景组件：优先渲染用户自定义背景图，缺失或解码失败时回退默认品牌渐变背景。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:torrid/app/theme/theme_book.dart';

/// 未配置自定义背景或图片损坏时展示的默认品牌渐变背景。
class DefaultBackground extends StatelessWidget {
  const DefaultBackground({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppTheme.primary.withAlpha(200),
            AppTheme.primaryContainer,
            AppTheme.surface,
          ],
          stops: const [0.0, 0.5, 1.0],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 100,
              height: 100,
              decoration: BoxDecoration(
                color: Colors.white.withAlpha(230),
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: AppTheme.primary.withAlpha(60),
                    blurRadius: 20,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: Icon(
                Icons.local_fire_department_rounded,
                size: 60,
                color: AppTheme.primary,
              ),
            ),
            const SizedBox(height: 24),
            Text(
              'TORRID',
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.bold,
                color: AppTheme.primary,
                letterSpacing: 4,
                decoration: TextDecoration.none,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '热情生活，每一天',
              style: TextStyle(
                fontSize: 14,
                color: AppTheme.onSurfaceVariant,
                letterSpacing: 2,
                decoration: TextDecoration.none,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 全屏渲染本地图片文件，解码失败时自动回退至 [DefaultBackground]。
class CustomImageBackground extends StatelessWidget {
  final File imageFile;

  const CustomImageBackground({super.key, required this.imageFile});

  @override
  Widget build(BuildContext context) {
    return Image.file(
      imageFile,
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
      errorBuilder: (_, __, ___) => const DefaultBackground(),
    );
  }
}

/// 背景容器入口：有文件时委托 [CustomImageBackground]，否则渲染 [DefaultBackground]。
class BackgroundWidget extends StatelessWidget {
  final File? imageFile;

  const BackgroundWidget({super.key, this.imageFile});

  @override
  Widget build(BuildContext context) {
    if (imageFile != null) {
      return CustomImageBackground(imageFile: imageFile!);
    }
    return const DefaultBackground();
  }
}
