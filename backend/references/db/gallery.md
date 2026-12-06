# 画廊数据

建表真源为 [sqlite.sql](sqlite.sql)，跨端编辑由 [Gallery CLI](../../gizmos/cmd/gallery/) 消费。

- `media_assets.hash` 是原件 SHA-256。`group_id` 指向主文件且保持单层；主文件软删/恢复会级联同步同组，`gallery execute` 删除主文件时一并移除组员。`gallery_library.id` 与 `<GALLERY_DIR>/.gallery.lock` 绑定库与目录，`/API/gallery/*` 传入不匹配的 `library_id` 返回 409。批量同步显式推进 `sync_count`，用 `gallery_processed_requests` 去重，并同步校验 `media_assets.last_processed_request`。
- `gallery execute` 清理已删/已编辑媒体的派生图（含 `AI/*_ai.jpg`）。应用 `edit_params` 后清空参数和过期 AI 产物，已归组人脸保留特征等待重检。无操作编辑只清参数。
- 图片用 `type=image`、`rotation`、`crop_left/top/right/bottom`。裁切坐标属于 EXIF 校正后、用户旋转前的原图。旋转是逆时针 90° 的倍数。
- 视频用 `type=video`、`trim_start_sec`、`trim_end_sec`、`duration`，单位秒。结束秒数非正时剪到结尾，未提供秒数时按 `trim_start_frame/trim_end_frame/fps` 换算。
- Go 校验同级名称和父子环并维护 `full_path`，删除标签级联清理子孙及关联。离线新建重试复用固定标签 ID。
- 含子孙标签的筛选先展开 ID 再查媒体，避免逐媒体执行递归查询。
