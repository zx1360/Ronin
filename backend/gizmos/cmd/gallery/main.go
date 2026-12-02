// Package main 提供 Gallery CLI 入口，负责媒体摄入（ingest）、删除与编辑执行（execute）及派生图重建（refresh）。
package main

import (
	"context"
	"flag"
	"fmt"
	"log"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"

	"monarch/gizmos/internal/gallery/pipeline"
	"monarch/gizmos/internal/gallery/refresh"
	"monarch/internal/galleryfs"
	"monarch/internal/service/db"
)

type galleryPaths struct {
	aiDir      string
	deletedDir string
	mediaDir   string
	previewDir string
	rawDir     string
	thumbsDir  string
}

func buildGalleryPaths(root string) galleryPaths {
	return galleryPaths{
		aiDir:      filepath.Join(root, galleryfs.AI),
		deletedDir: filepath.Join(root, galleryfs.Deleted),
		mediaDir:   filepath.Join(root, galleryfs.Media),
		previewDir: filepath.Join(root, galleryfs.Preview),
		rawDir:     filepath.Join(root, galleryfs.Raw),
		thumbsDir:  filepath.Join(root, galleryfs.Thumbs),
	}
}

func main() {
	mode := flag.String("mode", "ingest", "运行模式: ingest(摄入) | execute(执行删除与编辑) | refresh(修复派生图)")
	galleryDir := flag.String("gallery-root", "", "Gallery 根目录（必填）")
	concurrency := flag.Int("concurrency", 10, "并发处理数")
	batchSize := flag.Int("batch", 160, "批量写入大小")
	resize := flag.Int("resize", 0, "refresh 模式: 同时设置预览图最大边和缩略图边长（像素，>0 生效）")
	resizePreview := flag.Int("resizePreview", 0, "refresh 模式: 单独设置预览图最大边（像素，>0 生效）")
	resizeThumb := flag.Int("resizeThumb", 0, "refresh 模式: 单独设置缩略图边长（像素，>0 生效）")
	pruneMissing := flag.Bool("prune-missing", false, "execute 模式: 允许清理已标记删除且原件缺失的记录")
	flag.Parse()

	if *pruneMissing && *mode != "execute" {
		log.Fatal("-prune-missing 仅用于 execute")
	}
	if strings.TrimSpace(*galleryDir) == "" {
		flag.Usage()
		log.Fatal("必须通过 -gallery-root 指定 Gallery 根目录")
	}

	paths := buildGalleryPaths(*galleryDir)
	switch *mode {
	case "ingest":
	case "execute", "refresh":
		if info, err := os.Stat(paths.mediaDir); err != nil || !info.IsDir() {
			log.Fatalf("Media 目录不可用: %s", paths.mediaDir)
		}
	default:
		log.Fatalf("未知模式: %s (可选: ingest, execute, refresh)", *mode)
	}

	fmt.Println("========== Gallery CLI ==========")
	fmt.Printf("运行模式: %s\n", *mode)
	fmt.Printf("Gallery 目录: %s\n", *galleryDir)
	fmt.Printf("  - Raw (待处理): %s\n", paths.rawDir)
	fmt.Printf("  - Media (媒体): %s\n", paths.mediaDir)
	fmt.Printf("  - Thumbs (缩略图): %s\n", paths.thumbsDir)
	fmt.Printf("  - Preview (预览图): %s\n", paths.previewDir)
	fmt.Printf("  - Deleted (已删除): %s\n", paths.deletedDir)
	fmt.Println("=================================")

	// 先建库连接，再持目录互斥锁并校验图库绑定，防止并发 CLI 交叉写入或误操作异库。
	if err := db.InitGallery(galleryDBConfig()); err != nil {
		log.Fatal(err)
	}
	defer db.Close()
	lock, err := lockGallery(*galleryDir)
	if err != nil {
		log.Fatal(err)
	}
	defer lock.Close()

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	if err := checkLibrary(ctx, lock, paths.mediaDir); err != nil {
		log.Fatal(err)
	}

	// 捕获终止信号后触发取消，让已暂存批次在收尾后退出。
	sigChan := make(chan os.Signal, 1)
	signal.Notify(sigChan, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		<-sigChan
		log.Println("\n收到中断信号，正在优雅退出...")
		cancel()
	}()

	pipelineConfig := pipeline.Config{
		RawDir:      paths.rawDir,
		MediaDir:    paths.mediaDir,
		ThumbsDir:   paths.thumbsDir,
		PreviewDir:  paths.previewDir,
		AIDir:       paths.aiDir,
		DeletedDir:  paths.deletedDir,
		Concurrency: *concurrency,
		BatchSize:   *batchSize,
	}

	p := pipeline.NewPipeline(pipelineConfig)

	switch *mode {
	case "ingest":
		stats, err := p.RunIngestion(ctx)
		if stats != nil {
			printStats("摄入", stats)
		}
		if err != nil {
			log.Fatalf("摄入流水线执行失败: %v", err)
		}

	case "execute":
		stats, err := p.RunExecution(ctx, *pruneMissing)
		if stats != nil {
			printStats("执行", stats)
		}
		if err != nil {
			log.Fatalf("执行流水线执行失败: %v", err)
		}

	case "refresh":
		refresher, err := refresh.NewRefresher(refresh.Config{
			MediaDir:      paths.mediaDir,
			ThumbsDir:     paths.thumbsDir,
			PreviewDir:    paths.previewDir,
			Concurrency:   *concurrency,
			Resize:        *resize,
			ResizePreview: *resizePreview,
			ResizeThumb:   *resizeThumb,
		})
		if err != nil {
			log.Fatalf("refresh 配置无效: %v", err)
		}

		stats, err := refresher.Run(ctx)
		if stats != nil {
			printRefreshStats(stats)
		}
		if err != nil {
			log.Fatalf("refresh 执行失败: %v", err)
		}
	}
}

func printStats(mode string, stats *pipeline.Stats) {
	fmt.Println()
	fmt.Printf("========== %s统计 ==========\n", mode)
	fmt.Printf("总文件数: %d\n", stats.TotalFiles)
	fmt.Printf("处理成功: %d\n", stats.ProcessedFiles)
	fmt.Printf("重复文件: %d\n", stats.DuplicateFiles)
	fmt.Printf("处理失败: %d\n", stats.FailedFiles)
	fmt.Printf("删除文件: %d\n", stats.DeletedFiles)
	fmt.Printf("编辑文件: %d\n", stats.EditedFiles)
	fmt.Println("================================")
}

func printRefreshStats(stats *refresh.Stats) {
	fmt.Println()
	fmt.Println("========== refresh统计 ==========")
	fmt.Printf("总记录数: %d\n", stats.TotalRecords)
	fmt.Printf("原件不可用（已保留记录）: %d\n", stats.MissingSources)
	fmt.Printf("生成缩略图: %d\n", stats.Thumbnails)
	fmt.Printf("生成预览图: %d\n", stats.Previews)
	fmt.Printf("处理失败: %d\n", stats.FailedRecords)
	fmt.Println("================================")
}
