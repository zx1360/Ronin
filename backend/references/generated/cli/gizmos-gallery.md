# CLI Help Snapshot

- Command: gallery -h
- ExitCode: 0

```text
Usage of <binary>:
  -batch int
    	批量写入大小 (default 160)
  -concurrency int
    	并发处理数 (default 10)
  -gallery-root string
    	Gallery 根目录（必填）
  -mode string
    	运行模式: ingest(摄入) | execute(执行删除与编辑) | refresh(修复派生图) (default "ingest")
  -prune-missing
    	execute 模式: 允许清理已标记删除且原件缺失的记录
  -resize int
    	refresh 模式: 同时设置预览图最大边和缩略图边长（像素，>0 生效）
  -resizePreview int
    	refresh 模式: 单独设置预览图最大边（像素，>0 生效）
  -resizeThumb int
    	refresh 模式: 单独设置缩略图边长（像素，>0 生效）
```

