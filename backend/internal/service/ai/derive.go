package ai

// AI 专用派生档（长边 1024）的按需生成与本地磁盘缓存。
// 复用 GALLERY_DIR/AI/<ym>/<stem>_ai.jpg 目录约定，不写数据库、不改 media_assets，命中判断仅需一次 stat。

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	"log"
	"os"
	"path/filepath"

	"github.com/disintegration/imaging"
	"github.com/google/uuid"

	// 标准库与 WebP 解码器必须显式注册，imaging 才会认这些格式
	_ "golang.org/x/image/webp"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"

	"monarch/internal/config"
	"monarch/internal/galleryfs"
	"monarch/internal/model"
	"monarch/internal/service/media_probe"
)

const (
	// aiImageSize AI 专用档的长边像素。
	aiImageSize = 1024
	// aiImageQuality 派生图 JPEG 质量（与 gallery 派生图一致）。
	aiImageQuality = 85
)

// errAIUnavailable 无任何可用的图源。
var errAIUnavailable = errors.New("无可用图源")

// mediaPaths 一个媒体的派生图与原始文件路径（不存在时为空串）。
type mediaPaths struct {
	Preview string
	Thumb   string
	Media   string
}

// sourceImage 一个已就绪、可直接推理的图源。
type sourceImage struct {
	Path string
	Tier string // 实际档位（可能在 AI 档生成失败后退回 256 档）
}

// resolveSource 解析某媒体在指定档位下的推理图源。
//
// phash/embed 使用 preview256；face/ocr/vlm 优先按需生成并缓存 ai1024，生成失败时依次回退
// Preview → Thumb → 原图 Media（保留 TierPreview 标记，避免单张派生失败导致整批任务失败）。
func resolveSource(ctx context.Context, paths mediaPaths, tier string, mediaID uuid.UUID) (sourceImage, error) {
	if tier == model.TierAI {
		if aiPath, generated := ensureAIImage(ctx, paths, mediaID); aiPath != "" {
			return sourceImage{Path: aiPath, Tier: tierOrFallback(generated, tier)}, nil
		}
	}
	if paths.Preview != "" && fileExists(paths.Preview) {
		return sourceImage{Path: paths.Preview, Tier: model.TierPreview}, nil
	}
	if paths.Thumb != "" && fileExists(paths.Thumb) {
		return sourceImage{Path: paths.Thumb, Tier: model.TierPreview}, nil
	}
	if paths.Media != "" && fileExists(paths.Media) {
		return sourceImage{Path: paths.Media, Tier: model.TierPreview}, nil
	}
	return sourceImage{}, errAIUnavailable
}

// tierOrFallback 生成成功时返回目标档位，退回时返回 256 档。
func tierOrFallback(generated bool, tier string) string {
	if generated {
		return tier
	}
	return model.TierPreview
}

// ensureAIImage 返回 ai1024 档的可用路径；缺失时按需生成。第二个返回值为是否确为 AI 档。
func ensureAIImage(ctx context.Context, paths mediaPaths, mediaID uuid.UUID) (string, bool) {
	dst := aiDerivedPath(paths)
	if dst == "" {
		return "", false
	}
	if fileExists(dst) {
		return dst, true
	}
	if err := generateAIImage(ctx, paths, dst, mediaID); err != nil {
		log.Printf("[AI] 生成 1024 派生图失败（本张退回 256 档）: %v", err)
		return "", false
	}
	return dst, true
}

// aiDerivedPath 由既有派生图路径推导 AI 档路径（沿用 <ym>/<stem>_ai.jpg 命名）；无法推导时返回空串。
func aiDerivedPath(paths mediaPaths) string {
	return galleryfs.AIDerivedPath(config.AppConf.GalleryDir, paths.Preview, paths.Thumb)
}

// generateAIImage 生成 AI 专用档（长边 aiImageSize，保持比例，JPEG）。
//
// 源图优先取原图（Fit 不放大，用 256 预览档只能得到低清图，会降低人脸与文字识别质量）；
// 原图无法解码时依次回退预览档与缩略图，视频则经 ffmpeg 抽帧；动图按首帧处理。
func generateAIImage(ctx context.Context, paths mediaPaths, dst string, mediaID uuid.UUID) error {
	var candidates []string
	for _, src := range []string{paths.Media, paths.Preview, paths.Thumb} {
		if src != "" && fileExists(src) {
			candidates = append(candidates, src)
		}
	}
	if len(candidates) == 0 {
		return errAIUnavailable
	}

	var lastErr error
	for _, src := range candidates {
		if err := writeAIImage(src, dst); err != nil {
			lastErr = err
			continue
		}
		return nil
	}
	// 视频：预览档本已由入库流程取过帧，走到这里说明它也无法解码，只好再取一次原片
	frame, err := extractVideoFrame(ctx, mediaID, paths.Media)
	if err != nil {
		return fmt.Errorf("源图均无法解码: %w", lastErr)
	}
	if err := writeAIImageBytes(frame, dst); err != nil {
		return fmt.Errorf("写入视频帧失败: %w", err)
	}
	return nil
}

// writeAIImage 解码 src 并写出 AI 专用档。
func writeAIImage(src, dst string) error {
	img, err := imaging.Open(src, imaging.AutoOrientation(true))
	if err != nil {
		return err
	}
	return saveAIImage(imaging.Fit(img, aiImageSize, aiImageSize, imaging.Lanczos), dst)
}

// writeAIImageBytes 把已编码的图片字节（ffmpeg 取出的帧）转成 AI 专用档。
func writeAIImageBytes(raw []byte, dst string) error {
	img, err := imaging.Decode(bytes.NewReader(raw), imaging.AutoOrientation(true))
	if err != nil {
		return err
	}
	return saveAIImage(imaging.Fit(img, aiImageSize, aiImageSize, imaging.Lanczos), dst)
}

// saveAIImage 原子落盘：先写临时文件再改名，避免中断留下半张图被当作有效缓存。
//
// 显式按 JPEG 编码而不让 imaging 从扩展名猜格式：临时文件名是 .tmp，
// 靠扩展名推断会直接报"unsupported image format"。
func saveAIImage(img image.Image, dst string) error {
	dir := filepath.Dir(dst)
	if err := os.MkdirAll(dir, 0755); err != nil {
		return fmt.Errorf("创建 AI 派生图目录失败: %w", err)
	}
	file, err := os.CreateTemp(dir, ".ai-*.tmp")
	if err != nil {
		return fmt.Errorf("创建 AI 派生图失败: %w", err)
	}
	tmp := file.Name()
	if err := jpeg.Encode(file, img, &jpeg.Options{Quality: aiImageQuality}); err != nil {
		file.Close()
		_ = os.Remove(tmp)
		return fmt.Errorf("编码 AI 派生图失败: %w", err)
	}
	if err := file.Close(); err != nil {
		_ = os.Remove(tmp)
		return fmt.Errorf("写入 AI 派生图失败: %w", err)
	}
	if err := os.Rename(tmp, dst); err != nil {
		_ = os.Remove(tmp)
		return fmt.Errorf("保存 AI 派生图失败: %w", err)
	}
	return nil
}

// extractVideoFrame 用 ffmpeg 取视频 10% 位置的一帧（与 gallery 派生图的取帧位置一致），响应 ctx 取消。
func extractVideoFrame(ctx context.Context, mediaID uuid.UUID, src string) ([]byte, error) {
	if src == "" || !fileExists(src) {
		return nil, errAIUnavailable
	}
	info, err := media_probe.ProbeVideoContext(ctx, mediaID, src)
	if err != nil {
		return nil, err
	}
	sec := float64(info.DurationMs) / 1000 * 0.1
	if sec < 0.1 {
		sec = 0.1
	}
	return media_probe.ExtractFrameContext(ctx, mediaID, src, sec)
}

// fileExists 报告路径存在且是普通文件。
func fileExists(path string) bool {
	fi, err := os.Stat(path)
	return err == nil && !fi.IsDir()
}
