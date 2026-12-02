// Package processor 负责画廊图片/视频的缩略图、预览图生成与离线编辑执行。
//
// 所有输出文件均写到调用方给定的路径；源文件只读。视频取帧与剪辑依赖 PATH 中的
// ffmpeg/ffprobe，静态图原生解码失败时也会退回 ffmpeg 转换。
package processor

import (
	"bytes"
	"context"
	"fmt"
	"image"
	"image/color"
	"image/color/palette"
	"image/draw"
	"image/gif"
	"io"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/disintegration/imaging"
	_ "golang.org/x/image/webp" // WebP 解码支持

	"monarch/gizmos/internal/gallery/model"
)

const (
	ThumbSize   = 256 // 缩略图边长（中心裁剪为正方形）
	PreviewSize = 256 // 预览图最大边（保持比例）
	JpegQuality = 85  // JPEG 压缩质量

	ffmpegTimeout = 5 * time.Minute
)

// ErrNoOp 表示编辑参数实际为无操作（无需处理），
// 调用方应跳过文件搬移并仅清除数据库中的 edit_params。
var ErrNoOp = fmt.Errorf("编辑参数为无操作")

// GenerateRequest 描述一次派生图生成请求。
type GenerateRequest struct {
	NeedThumb   bool
	NeedPreview bool
	ThumbSize   int
	PreviewSize int
}

// Processor 绑定缩略图与预览图输出根目录并调度派生图生成。
type Processor struct {
	thumbsDir  string
	previewDir string
}

// NewProcessor 创建绑定指定缩略图与预览图根目录的处理器。
func NewProcessor(thumbsDir, previewDir string) *Processor {
	return &Processor{thumbsDir: thumbsDir, previewDir: previewDir}
}

// ProcessResult 返回相对于 thumbsDir/previewDir 的派生图路径。
type ProcessResult struct {
	ThumbPath   string
	PreviewPath string
}

// DerivedRelPaths 返回相对于 Thumbs/Preview 根目录的派生图路径。
func DerivedRelPaths(yearMonth, fileName string, isGIF bool) (thumbRel, previewRel string) {
	baseName := strings.TrimSuffix(filepath.Base(fileName), filepath.Ext(fileName))
	ext := ".jpg"
	if isGIF {
		ext = ".gif"
	}
	join := func(name string) string {
		if yearMonth == "" || yearMonth == "." {
			return name
		}
		return filepath.Join(yearMonth, name)
	}
	return join(baseName + "_thumb" + ext), join(baseName + "_preview" + ext)
}

// Process 为媒体文件生成缩略图与预览图，返回相对 thumbsDir/previewDir 的路径。
func (p *Processor) Process(fileInfo *model.FileInfo, mediaPath, yearMonth string) (*ProcessResult, error) {
	isGIF := fileInfo.IsAnimated && fileInfo.Extension == ".gif"
	thumbRel, previewRel := DerivedRelPaths(yearMonth, fileInfo.FileName, isGIF)
	thumbFullPath := filepath.Join(p.thumbsDir, thumbRel)
	previewFullPath := filepath.Join(p.previewDir, previewRel)
	for _, dir := range []string{filepath.Dir(thumbFullPath), filepath.Dir(previewFullPath)} {
		if err := os.MkdirAll(dir, 0755); err != nil {
			return nil, fmt.Errorf("创建派生图目录失败: %w", err)
		}
	}

	err := Generate(mediaPath, thumbFullPath, previewFullPath, GenerateRequest{
		NeedThumb:   true,
		NeedPreview: true,
		ThumbSize:   ThumbSize,
		PreviewSize: PreviewSize,
	}, fileInfo.IsVideo, isGIF)
	if err != nil {
		return nil, err
	}

	return &ProcessResult{ThumbPath: thumbRel, PreviewPath: previewRel}, nil
}

// Generate 从 srcPath 生成缩略图/预览图到给定绝对路径。
//
// 目录必须由调用方预先创建；isVideo/isGIF 决定走哪条处理管线，
// 二者都为 false 时按静态图片处理（原生解码失败会自动用 ffmpeg 兜底）。
func Generate(srcPath, thumbPath, previewPath string, req GenerateRequest, isVideo, isGIF bool) error {
	if !req.NeedThumb && !req.NeedPreview {
		return nil
	}
	if req.ThumbSize <= 0 {
		req.ThumbSize = ThumbSize
	}
	if req.PreviewSize <= 0 {
		req.PreviewSize = PreviewSize
	}

	if isVideo {
		return processVideo(srcPath, thumbPath, previewPath, req)
	}
	if isGIF {
		return processAnimatedGif(srcPath, thumbPath, previewPath, req)
	}
	return processImage(srcPath, thumbPath, previewPath, req)
}

// processImage 解码静态图（自动校正 EXIF 方向）并按需写出中心裁剪缩略图与等比预览图。
func processImage(srcPath, thumbPath, previewPath string, req GenerateRequest) error {
	src, err := openImageWithFallback(srcPath)
	if err != nil {
		return fmt.Errorf("打开图片失败: %w", err)
	}

	if req.NeedThumb {
		thumb := imaging.Fill(src, req.ThumbSize, req.ThumbSize, imaging.Center, imaging.Lanczos)
		if err := writeJPEG(thumbPath, thumb); err != nil {
			return fmt.Errorf("保存缩略图失败: %w", err)
		}
	}
	if req.NeedPreview {
		preview := imaging.Fit(src, req.PreviewSize, req.PreviewSize, imaging.Lanczos)
		if err := writeJPEG(previewPath, preview); err != nil {
			return fmt.Errorf("保存预览图失败: %w", err)
		}
	}
	return nil
}

// processVideo 取视频 10% 位置的一帧作为源图，再走图片处理管线
func processVideo(srcPath, thumbPath, previewPath string, req GenerateRequest) error {
	duration, err := getVideoDuration(srcPath)
	if err != nil {
		duration = 10.0 // 探测失败时退化为固定 1s 位置
	}
	seekTime := duration * 0.1

	tempFrame, err := tempFilePath("gallery_frame_", ".jpg")
	if err != nil {
		return err
	}
	defer os.Remove(tempFrame)

	if output, err := runFFmpeg(
		"-ss", strconv.FormatFloat(seekTime, 'f', 2, 64),
		"-i", srcPath,
		"-vframes", "1",
		"-q:v", "2",
		"-y", tempFrame,
	); err != nil {
		return fmt.Errorf("ffmpeg 提取帧失败: %w, 输出: %s", err, output)
	}
	if _, err := os.Stat(tempFrame); err != nil {
		return fmt.Errorf("ffmpeg 未能生成帧图片")
	}

	return processImage(tempFrame, thumbPath, previewPath, req)
}

// processAnimatedGif 处理动态 GIF（缩略图与预览图都保留动画）
func processAnimatedGif(srcPath, thumbPath, previewPath string, req GenerateRequest) error {
	file, err := os.Open(srcPath)
	if err != nil {
		return fmt.Errorf("打开 GIF 失败: %w", err)
	}
	gifImg, err := gif.DecodeAll(file)
	file.Close()
	if err != nil {
		return fmt.Errorf("解码 GIF 失败: %w", err)
	}

	if req.NeedThumb {
		thumbGif, err := resizeGif(gifImg, req.ThumbSize, req.ThumbSize, true)
		if err != nil {
			return fmt.Errorf("生成 GIF 缩略图失败: %w", err)
		}
		if err := writeGif(thumbPath, thumbGif); err != nil {
			return fmt.Errorf("保存 GIF 缩略图失败: %w", err)
		}
	}
	if req.NeedPreview {
		previewGif, err := resizeGif(gifImg, req.PreviewSize, req.PreviewSize, false)
		if err != nil {
			return fmt.Errorf("生成 GIF 预览图失败: %w", err)
		}
		if err := writeGif(previewPath, previewGif); err != nil {
			return fmt.Errorf("保存 GIF 预览图失败: %w", err)
		}
	}
	return nil
}

// writeAtomic 先写入同目录临时文件再原子改名，避免中断留下半成品派生图。
func writeAtomic(path string, encode func(io.Writer) error) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".ronin-derived-*.tmp")
	if err != nil {
		return err
	}
	tmp := file.Name()
	if err := encode(file); err != nil {
		file.Close()
		_ = os.Remove(tmp)
		return err
	}
	if err := file.Close(); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

func writeJPEG(path string, img image.Image) error {
	return writeAtomic(path, func(w io.Writer) error {
		return imaging.Encode(w, img, imaging.JPEG, imaging.JPEGQuality(JpegQuality))
	})
}

func writeGif(path string, g *gif.GIF) error {
	return writeAtomic(path, func(w io.Writer) error {
		return gif.EncodeAll(w, g)
	})
}

// resizeGif 先合成增量帧，再缩放完整画布，保留偏移、透明区域与帧时序。
func resizeGif(g *gif.GIF, width, height int, crop bool) (*gif.GIF, error) {
	if len(g.Image) == 0 {
		return nil, fmt.Errorf("GIF 没有帧")
	}
	var background color.Color = color.Transparent
	if int(g.BackgroundIndex) < len(g.Image[0].Palette) {
		background = g.Image[0].Palette[g.BackgroundIndex]
	}
	colors := color.Palette{background}
	seen := map[[4]uint32]bool{}
	addColor := func(c color.Color) {
		r, g, b, a := c.RGBA()
		key := [4]uint32{r, g, b, a}
		if !seen[key] {
			colors = append(colors, c)
			seen[key] = true
		}
	}
	r, green, b, a := background.RGBA()
	seen[[4]uint32{r, green, b, a}] = true
palettes:
	for _, frame := range g.Image {
		for _, c := range frame.Palette {
			addColor(c)
			if len(colors) > 256 {
				colors = append(color.Palette{background}, palette.Plan9[:255]...)
				break palettes
			}
		}
	}
	canvasW, canvasH := g.Config.Width, g.Config.Height
	if canvasW <= 0 || canvasH <= 0 {
		b := g.Image[0].Bounds()
		canvasW, canvasH = b.Max.X, b.Max.Y
	}
	canvas := image.NewNRGBA(image.Rect(0, 0, canvasW, canvasH))
	clear := func(rect image.Rectangle) {
		draw.Draw(canvas, rect, &image.Uniform{C: background}, image.Point{}, draw.Src)
	}
	clear(canvas.Bounds())
	out := &gif.GIF{Image: make([]*image.Paletted, len(g.Image)), Delay: append([]int(nil), g.Delay...), LoopCount: g.LoopCount, Disposal: make([]byte, len(g.Image))}
	for i, frame := range g.Image {
		disposal := byte(0)
		if i < len(g.Disposal) {
			disposal = g.Disposal[i]
		}
		var previous *image.NRGBA
		if disposal == gif.DisposalPrevious {
			previous = imaging.Clone(canvas)
		}
		draw.Draw(canvas, frame.Bounds(), frame, frame.Bounds().Min, draw.Over)
		var resized *image.NRGBA
		if crop {
			resized = imaging.Fill(canvas, width, height, imaging.Center, imaging.Lanczos)
		} else {
			resized = imaging.Fit(canvas, width, height, imaging.Lanczos)
		}
		paletted := image.NewPaletted(resized.Bounds(), colors)
		draw.FloydSteinberg.Draw(paletted, paletted.Bounds(), resized, image.Point{})
		out.Image[i] = paletted
		out.Disposal[i] = gif.DisposalBackground
		switch disposal {
		case gif.DisposalPrevious:
			canvas = previous
		case gif.DisposalBackground:
			clear(frame.Bounds())
		}
	}
	bounds := out.Image[0].Bounds()
	out.Config = image.Config{ColorModel: colors, Width: bounds.Dx(), Height: bounds.Dy()}
	return out, nil
}

// openImageWithFallback 打开图片，原生解码失败时用 ffmpeg 转为标准 JPEG 再解码
func openImageWithFallback(srcPath string) (image.Image, error) {
	src, err := imaging.Open(srcPath, imaging.AutoOrientation(true))
	if err == nil {
		return src, nil
	}
	log.Printf("原生解码失败 (%v)，使用 ffmpeg 后备: %s", err, filepath.Base(srcPath))

	tempJPEG, err := tempFilePath("gallery_conv_", ".jpg")
	if err != nil {
		return nil, err
	}
	defer os.Remove(tempJPEG)

	if output, err := runFFmpeg(
		"-i", srcPath,
		"-qmin", "1",
		"-q:v", "2",
		"-y", tempJPEG,
	); err != nil {
		return nil, fmt.Errorf("ffmpeg 转换图片失败: %w, 输出: %s", err, output)
	}

	src, err = imaging.Open(tempJPEG, imaging.AutoOrientation(true))
	if err != nil {
		return nil, fmt.Errorf("打开 ffmpeg 转换后的图片失败: %w", err)
	}
	return src, nil
}

// getVideoDuration 通过 ffprobe 探测容器时长（秒）。
func getVideoDuration(videoPath string) (float64, error) {
	ctx, cancel := context.WithTimeout(context.Background(), ffmpegTimeout)
	defer cancel()

	var out bytes.Buffer
	cmd := exec.CommandContext(ctx, "ffprobe",
		"-v", "error",
		"-show_entries", "format=duration",
		"-of", "default=noprint_wrappers=1:nokey=1",
		videoPath,
	)
	cmd.Stdout = &out
	if err := cmd.Run(); err != nil {
		return 0, err
	}
	return strconv.ParseFloat(strings.TrimSpace(out.String()), 64)
}

// runFFmpeg 执行一次 ffmpeg 调用（带超时），返回合并输出用于错误上报。
func runFFmpeg(args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), ffmpegTimeout)
	defer cancel()

	output, err := exec.CommandContext(ctx, "ffmpeg", args...).CombinedOutput()
	return string(output), err
}

// tempFilePath 在系统临时目录创建一个空文件并返回其路径（供 ffmpeg 覆写）。
func tempFilePath(prefix, ext string) (string, error) {
	file, err := os.CreateTemp("", prefix+"*"+ext)
	if err != nil {
		return "", fmt.Errorf("创建临时文件失败: %w", err)
	}
	name := file.Name()
	if err := file.Close(); err != nil {
		return "", fmt.Errorf("关闭临时文件失败: %w", err)
	}
	return name, nil
}
