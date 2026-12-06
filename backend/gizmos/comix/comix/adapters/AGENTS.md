# 站点适配器

实现 `BaseAdapter` 的 `search`、`get_chapters`、`_fetch_chapter_image_urls`。候选走 `normalize_match`，线路与下载走基类，浏览器走 `open_browser_page()`。注册顺序决定站点尝试顺序。

- manhuayu 和 nicemh 先读 `chapter_images`，分别回退滚动采集与网络响应。nicemh 允许缺页。
- morui 从 `chapterImages` 读取 CDN 路径。xmanhua 页面、搜索与接口请求固定桌面 UA 并解码 packer（图片下载走基类随机头）。
