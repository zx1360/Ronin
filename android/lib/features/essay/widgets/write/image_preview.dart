// 随笔编辑页的已选图片三列网格预览组件，支持点击右上角按钮移除单张图片。
import 'package:flutter/material.dart';
import 'package:torrid/core/widgets/file_img_builder/file_img_builder.dart';

/// 在随笔写作页以 3 列宫格展示已附图片，点击关闭角标回调 [onRemove] 传入对应索引。
class ImagePreview extends StatelessWidget {
  final List<String> images;
  final ValueChanged<int> onRemove;

  const ImagePreview({super.key, required this.images, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
        childAspectRatio: 1,
      ),
      itemCount: images.length,
      itemBuilder: (context, index) {
        return Stack(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox.expand(
                child: FileImageBuilder(
                  relativeImagePath: images[index],
                  isOriginScale: true,
                ),
              ),
            ),
            Positioned(
              top: 4,
              right: 4,
              child: GestureDetector(
                onTap: () => onRemove(index),
                child: Container(
                  width: 20,
                  height: 20,
                  decoration: const BoxDecoration(
                    color: Colors.black54,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.close, color: Colors.white, size: 16),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
