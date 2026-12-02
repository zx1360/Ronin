// MediasBrowserPage 多选态底部操作栏与批量分享、捆绑、软删除/恢复动作实现。

part of '../../pages/medias_browser_page.dart';

extension _BrowserBatchActions on _MediasBrowserPageState {
  Widget _buildBottomBar() {
    if (_working) {
      return const SafeArea(
        child: SizedBox(
          height: 56,
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    final allAssets = ref.read(galleryBrowsingAssetsProvider).value ?? [];
    final byId = {for (final asset in allAssets) asset.id: asset};
    final selected = [
      for (final id in _selectionOrder)
        if (byId[id] != null) byId[id]!,
    ];
    final hasDeletedSelected = selected.any((asset) => asset.isDeleted);
    final hasNonDeletedSelected = selected.any((asset) => !asset.isDeleted);

    return Container(
      color: Colors.grey[900],
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      child: SafeArea(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            _BottomButton(
              icon: Icons.share,
              label: '分享',
              onPressed: () => showMediaShareDialog(
                context,
                ref.read(apiClientManagerProvider),
                selected,
              ),
            ),
            if (_selectedIds.length >= 2 &&
                !hasDeletedSelected &&
                ref.read(galleryGroupProvider) == null)
              _BottomButton(
                icon: Icons.link,
                label: '捆绑',
                onPressed: _bundleSelected,
              ),
            if (hasDeletedSelected)
              _BottomButton(
                icon: Icons.restore,
                label: '恢复',
                color: Colors.green,
                onPressed: _restoreSelected,
              ),
            if (hasNonDeletedSelected)
              _BottomButton(
                icon: Icons.delete,
                label: '删除',
                color: Colors.red,
                onPressed: _deleteSelected,
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _bundleSelected() async {
    if (_working || _selectionOrder.length < 2) return;
    final byId = {
      for (final asset
          in ref.read(mediaAssetListProvider).value ?? <MediaAsset>[])
        asset.id: asset,
    };
    final selected = [
      for (final id in _selectionOrder)
        if (byId[id] != null) byId[id]!,
    ];
    if (selected.length < 2 || selected.any((a) => a.isDeleted)) return;
    final storage = ref.read(galleryStorageProvider);
    final thumbFutures = {
      for (final asset in selected)
        asset.id: asset.thumbPath == null
            ? Future<File?>.value(null)
            : storage.getThumbFile(asset.thumbPath!),
    };
    final result = await showBundleLeadDialog(
      context,
      selected,
      title: '选择分组主文件',
      description: '列表中显示主文件，其他成员可在详情中查看。已有分组会合并，文件各自的标签、备注和编辑保持独立。',
      canLead: (_) => true,
      thumbnailBuilder: (asset) => FutureBuilder<File?>(
        future: thumbFutures[asset.id],
        builder: (_, snapshot) => snapshot.data == null
            ? Icon(asset.isVideo ? Icons.videocam : Icons.image)
            : Image.file(snapshot.data!, fit: BoxFit.cover),
      ),
    );
    if (result == null || !mounted) return;
    await _runSelectionAction(
      () => ref
          .read(mediaAssetListProvider.notifier)
          .bundleMedia(result.leadId, result.memberIds),
    );
  }

  Future<void> _deleteSelected() async {
    if (_working) return;
    final ids = _selectedIds.toList();
    final confirmed = await showConfirmDialog(
      context: context,
      title: '标记删除',
      content: '标记删除所选 ${ids.length} 项及其组成员？后端执行清理前可以恢复。',
      confirmText: '标记删除',
      danger: true,
    );
    if (!confirmed || !mounted) return;
    await _runSelectionAction(
      () => ref.read(mediaAssetListProvider.notifier).batchMarkDeleted(ids),
    );
  }

  Future<void> _restoreSelected() async {
    final ids = _selectedIds.toList();
    await _runSelectionAction(
      () => ref
          .read(mediaAssetListProvider.notifier)
          .batchMarkDeleted(ids, deleted: false),
    );
  }
}
