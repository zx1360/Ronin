// Package galleryfs 定义画廊目录布局、支持媒体扩展名、MIME 映射与路径安全工具。
package galleryfs

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// 画廊根目录下各子目录名（Monarch 与 Gallery CLI 共用）。
const (
	Raw     = "Raw"
	Media   = "Media"
	Thumbs  = "Thumbs"
	Preview = "Preview"
	Deleted = "Deleted"
	AI      = "AI"
)

// SupportedImageExts 受支持的静态/动态图片扩展名集合（小写含点）。
var SupportedImageExts = map[string]bool{
	".jpg": true, ".jpeg": true, ".png": true, ".webp": true,
	".gif": true, ".bmp": true, ".tiff": true, ".tif": true,
	".heic": true, ".heif": true, ".avif": true,
}

// SupportedVideoExts 受支持的视频扩展名集合（小写含点）。
var SupportedVideoExts = map[string]bool{
	".mp4": true, ".mov": true, ".avi": true, ".mkv": true,
	".wmv": true, ".flv": true, ".webm": true, ".m4v": true,
	".3gp": true, ".ts": true,
}

// AnimatedImageExts 按动图处理的图片扩展名集合（小写含点）。
var AnimatedImageExts = map[string]bool{
	".gif": true, ".webp": true, ".apng": true,
}

// ExtToMimeType 扩展名到 MIME 类型的静态映射表。
var ExtToMimeType = map[string]string{
	".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png",
	".webp": "image/webp", ".gif": "image/gif", ".bmp": "image/bmp",
	".tiff": "image/tiff", ".tif": "image/tiff", ".heic": "image/heic",
	".heif": "image/heif", ".avif": "image/avif",
	".mp4": "video/mp4", ".mov": "video/quicktime", ".avi": "video/x-msvideo",
	".mkv": "video/x-matroska", ".wmv": "video/x-ms-wmv", ".flv": "video/x-flv",
	".webm": "video/webm", ".m4v": "video/x-m4v", ".3gp": "video/3gpp", ".ts": "video/mp2t",
}

// IsSupportedExt 报告扩展名是否属于受支持的图片或视频格式。
func IsSupportedExt(ext string) bool {
	ext = strings.ToLower(ext)
	return SupportedImageExts[ext] || SupportedVideoExts[ext]
}

// IsVideoExt 报告扩展名是否为受支持的视频格式。
func IsVideoExt(ext string) bool {
	return SupportedVideoExts[strings.ToLower(ext)]
}

// IsAnimatedExt 报告扩展名是否为动图格式。
func IsAnimatedExt(ext string) bool {
	return AnimatedImageExts[strings.ToLower(ext)]
}

// MimeTypeForExt 返回扩展名对应的 MIME 类型，未知扩展名回退 application/octet-stream。
func MimeTypeForExt(ext string) string {
	if mime, ok := ExtToMimeType[strings.ToLower(ext)]; ok {
		return mime
	}
	return "application/octet-stream"
}

// RelativePath 规范化相对路径，并拒绝 "."、绝对路径、上级穿越及平台保留名。
func RelativePath(path string) (string, bool) {
	path = filepath.Clean(filepath.FromSlash(strings.TrimSpace(path)))
	return path, path != "." && filepath.IsLocal(path)
}

// IsSafeFileName 校验单层文件名，禁止路径分隔符、上级引用与平台保留名。
func IsSafeFileName(name string) bool {
	return name != "" && name == filepath.Base(name) && filepath.IsLocal(name) &&
		name != "." && !strings.ContainsAny(name, "/\\")
}

var (
	ErrInvalidRelativePath = errors.New("相对路径非法或越出根目录")
	ErrPathOutsideRoot     = errors.New("路径越出根目录")
)

// ResolveUnderRoot 将相对路径解析为 root 下的绝对路径；已存在的目标还须通过符号链接校验。
func ResolveUnderRoot(root, relPath string) (string, error) {
	relative := filepath.Clean(filepath.FromSlash(relPath))
	if relative == "." || !filepath.IsLocal(relative) {
		return "", fmt.Errorf("%w: %s", ErrInvalidRelativePath, relPath)
	}
	absRoot, err := filepath.Abs(root)
	if err != nil {
		return "", fmt.Errorf("解析根目录失败: %w", err)
	}
	target := filepath.Join(absRoot, relative)
	resolvedTarget, err := filepath.EvalSymlinks(target)
	if errors.Is(err, os.ErrNotExist) {
		return target, nil
	}
	if err != nil {
		return "", err
	}
	resolvedRoot, err := filepath.EvalSymlinks(absRoot)
	if err != nil {
		return "", err
	}
	within, err := filepath.Rel(resolvedRoot, resolvedTarget)
	if err != nil || within == "." || !filepath.IsLocal(within) {
		return "", fmt.Errorf("%w: %s", ErrPathOutsideRoot, relPath)
	}
	return target, nil
}

// AIDerivedPath 从 Preview/Thumbs 路径推导出对应的 GALLERY_DIR/AI/<ym>/<stem>_ai.jpg 路径。
func AIDerivedPath(galleryDir string, candidates ...string) string {
	previewRoot := filepath.Join(galleryDir, Preview)
	thumbsRoot := filepath.Join(galleryDir, Thumbs)
	base := ""
	for _, candidate := range candidates {
		candidate = strings.TrimSpace(candidate)
		if candidate == "" {
			continue
		}
		rel := candidate
		for _, root := range []string{previewRoot, thumbsRoot} {
			if r, err := filepath.Rel(root, candidate); err == nil && r != "." && filepath.IsLocal(r) {
				rel = r
				break
			}
		}
		base = filepath.FromSlash(rel)
		break
	}
	if base == "" {
		return ""
	}
	dir := filepath.Dir(base)
	name := filepath.Base(base)
	stem := strings.TrimSuffix(name, filepath.Ext(name))
	for _, suffix := range []string{"_preview", "_thumb"} {
		if strings.HasSuffix(stem, suffix) {
			stem = strings.TrimSuffix(stem, suffix)
			break
		}
	}
	return filepath.Join(galleryDir, AI, dir, stem+"_ai.jpg")
}

// HashFile 流式计算文件内容的 SHA-256 摘要。
func HashFile(path string) ([]byte, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	hash := sha256.New()
	if _, err := io.Copy(hash, f); err != nil {
		return nil, err
	}
	return hash.Sum(nil), nil
}
