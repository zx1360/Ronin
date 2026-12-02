// 个人页顶部用户资料卡片：展示本机头像、昵称与签名，点击进入个人资料编辑页。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:torrid/core/widgets/file_img_builder/file_img_builder.dart';
import 'package:torrid/providers/personalization/personalization_providers.dart';

/// 个人中心用户信息入口卡片，监听 [appSettingsProvider] 实时反映资料变更。
class UserTile extends ConsumerWidget {
  const UserTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider);

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: ListTile(
        leading: _buildAvatar(settings.avatarPath),
        title: Text(
          settings.nickname,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w500),
        ),
        subtitle: Text(
          settings.signature,
          style: TextStyle(fontSize: 14, color: Colors.grey[600]),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: const Icon(
          Icons.arrow_forward_ios,
          size: 18,
        ),
        onTap: () {
          context.pushNamed("profile_user");
        },
      ),
    );
  }

  Widget _buildAvatar(String? avatarPath) {
    if (avatarPath != null && avatarPath.isNotEmpty) {
      return ClipOval(
        child: FileImageBuilder(
          relativeImagePath: avatarPath,
          width: 60,
          height: 60,
          placeholder: _defaultAvatar(),
          errorWidget: _defaultAvatar(),
        ),
      );
    }
    return _defaultAvatar();
  }

  Widget _defaultAvatar() {
    return const CircleAvatar(
      radius: 30,
      backgroundImage: AssetImage("assets/icons/six.ico"),
    );
  }
}
