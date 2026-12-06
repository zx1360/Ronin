// 应用首页：全屏展示个性化背景，点击背景拉出左侧功能菜单，并随偏好变更即时刷新。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:torrid/app/theme/theme_book.dart';
import 'package:torrid/core/services/io/io_service.dart';
import 'package:torrid/core/services/personalization/personalization_service.dart';
import 'package:torrid/core/services/storage/prefs_service.dart';
import 'package:torrid/features/home/back_handler.dart';
import 'package:torrid/features/home/widgets/home_background.dart';
import 'package:torrid/features/home/widgets/menu_button.dart';
import 'package:torrid/providers/personalization/personalization_providers.dart';

const double _menuWidthRatio = 0.7;
const Duration _animationDuration = Duration(milliseconds: 250);
const double _largeSpacing = 60.0;
const double _mediumSpacing = 30.0;
const double _smallSpacing = 8.0;
const double _buttonVerticalPadding = 3.0;
const double _dividerThickness = 1.2;
const double _boxShadowBlurRadius = 14.0;
const double _boxShadowSpreadRadius = 1.0;
const Offset _boxShadowOffset = Offset(4, 0);
const double _imageOpacity = 0.28;

/// 应用主入口页，承载全屏背景与侧滑功能抽屉。
class HomePage extends ConsumerStatefulWidget {
  /// 启动页传入的初始背景图相对路径；为空时随机抽取或回退默认背景。
  final String? bgPath;
  const HomePage({super.key, this.bgPath});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<Offset> _slideAnimation;
  late Animation<double> _opacityAnimation;

  bool _isMenuOpen = false;

  final PersonalizationService _personalizationService =
      PersonalizationService();
  String _motto = '';
  File? _bgFile;
  File? _sidebarFile;

  // 递增代际号：防止偏好连续变更时较慢的异步文件读取覆写最新状态。
  int _personalizationLoad = 0;

  // 末项固定作为底部独立展示的「个人」入口，前面项渲染在可滚动列表中。
  final List<HomeMenuItem> _menuItems = [
    const HomeMenuItem(name: "积微", icon: Icons.book, route: "booklet"),
    const HomeMenuItem(name: "随笔", icon: Icons.description, route: "essay"),
    const HomeMenuItem(
      name: "对话",
      icon: Icons.chat_bubble_outline,
      route: "chat",
    ),
    const HomeMenuItem(
      name: '时迹',
      icon: Icons.timelapse_rounded,
      route: 'trace',
    ),
    const HomeMenuItem(
      name: "其他",
      icon: Icons.account_tree_rounded,
      route: "others",
    ),
    const HomeMenuItem(name: "个人", icon: Icons.person, route: "profile"),
  ];

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: _animationDuration,
    );

    _slideAnimation = Tween<Offset>(
      begin: const Offset(-1, 0),
      end: const Offset(0, 0),
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

    _opacityAnimation = Tween<double>(
      begin: 0,
      end: 0.5,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

    _reloadPersonalization(initial: true);
  }

  Future<void> _reloadPersonalization({bool initial = false}) async {
    final generation = ++_personalizationLoad;
    final path = initial && widget.bgPath?.isNotEmpty == true
        ? widget.bgPath
        : _personalizationService.getRandomBackgroundImage();
    final sidebar = _personalizationService.getRandomSidebarImage();
    final motto = _personalizationService.getRandomMotto();
    final images = await Future.wait([
      path == null ? Future<File?>.value() : IoService.getImageFile(path),
      sidebar == null ? Future<File?>.value() : IoService.getImageFile(sidebar),
    ]);
    if (!mounted || generation != _personalizationLoad) return;
    setState(() {
      _motto = motto;
      _bgFile = images[0];
      _sidebarFile = images[1];
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _toggleMenu() {
    setState(() {
      _isMenuOpen = !_isMenuOpen;
      _isMenuOpen ? _controller.forward() : _controller.reverse();
    });
  }

  /// 根据路由名称导航，并在导航后关闭菜单
  void _navigateTo(String route) {
    context.pushNamed(route);
    if (_isMenuOpen) {
      _toggleMenu();
    }
  }

  @override
  Widget build(BuildContext context) {
    // 监听偏好设置变化，即时刷新背景图 / 座右铭
    ref.listen<AppSettings>(appSettingsProvider, (prev, next) {
      if (prev != next) {
        _reloadPersonalization();
      }
    });

    final size = MediaQuery.of(context).size;
    final menuWidth = size.width * _menuWidthRatio;

    return BackHandler(
      onBack: () {
        if (!_isMenuOpen) return false;
        _toggleMenu();
        return true;
      },
      child: Scaffold(
        backgroundColor: AppTheme.background,
        body: Stack(
          children: [
            Semantics(
              label: '打开侧边菜单',
              button: true,
              enabled: !_isMenuOpen,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: !_isMenuOpen ? _toggleMenu : null,
                child: Container(
                  constraints: const BoxConstraints.expand(),
                  child: _buildMainBackground(),
                ),
              ),
            ),

            IgnorePointer(
              ignoring: !_isMenuOpen,
              child: FadeTransition(
                opacity: _opacityAnimation,
                child: GestureDetector(
                  onTap: _toggleMenu,
                  child: Container(color: Colors.black),
                ),
              ),
            ),

            ExcludeSemantics(
              excluding: !_isMenuOpen,
              child: IgnorePointer(
                ignoring: !_isMenuOpen,
                child: SlideTransition(
                  position: _slideAnimation,
                  child: _buildSideMenu(menuWidth, size.height),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMainBackground() {
    return BackgroundWidget(imageFile: _bgFile);
  }

  Widget _buildSideMenu(double menuWidth, double height) {
    return Container(
      width: menuWidth,
      height: height,
      decoration: _buildSideMenuDecoration(),
      child: Column(
        children: [
          const SizedBox(height: _largeSpacing),
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: _mediumSpacing,
              vertical: _smallSpacing,
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _motto,
                style: TextStyle(
                  fontFamily: "kaiti",
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.primary,
                  letterSpacing: 0.8,
                ),
              ),
            ),
          ),
          Divider(
            height: _mediumSpacing,
            thickness: _dividerThickness,
            color: AppTheme.primaryContainer.withAlpha(102),
            indent: _mediumSpacing,
            endIndent: _mediumSpacing,
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              itemCount: _menuItems.length - 1,
              itemBuilder: (context, index) {
                final button = _menuItems[index];
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: _buttonVerticalPadding,
                  ),
                  child: MenuButton(
                    info: button,
                    onSelect: _navigateTo,
                    textColor: AppTheme.onSurface,
                    highlightColor: AppTheme.primaryContainer.withAlpha(77),
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: _mediumSpacing,
              vertical: _smallSpacing,
            ),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: AppTheme.surfaceContainerHighest.withAlpha(77),
              ),
              child: MenuButton(
                info: _menuItems.last,
                onSelect: _navigateTo,
                textColor: AppTheme.primary,
                highlightColor: AppTheme.primaryContainer.withAlpha(64),
              ),
            ),
          ),
          const SizedBox(height: _largeSpacing),
        ],
      ),
    );
  }

  BoxDecoration _buildSideMenuDecoration() {
    if (_sidebarFile != null) {
      return BoxDecoration(
        image: DecorationImage(
          image: FileImage(_sidebarFile!),
          fit: BoxFit.cover,
          opacity: _imageOpacity,
          onError: (_, __) {
            // 静默忽略解码失败，保留下方纯色容器背景。
          },
        ),
        color: AppTheme.surfaceContainer,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withAlpha(30),
            blurRadius: _boxShadowBlurRadius,
            spreadRadius: _boxShadowSpreadRadius,
            offset: _boxShadowOffset,
          ),
        ],
      );
    }

    return BoxDecoration(
      color: AppTheme.surfaceContainer,
      boxShadow: [
        BoxShadow(
          color: Colors.black.withAlpha(30),
          blurRadius: _boxShadowBlurRadius,
          spreadRadius: _boxShadowSpreadRadius,
          offset: _boxShadowOffset,
        ),
      ],
    );
  }
}
