package galleryfs

import (
	"crypto/sha256"
	"io"
	"os"
	"path/filepath"
	"strings"
)

const (
	Raw     = "Raw"
	Media   = "Media"
	Thumbs  = "Thumbs"
	Preview = "Preview"
	Deleted = "Deleted"
	AI      = "AI"
)

var SupportedImageExts = map[string]bool{
	".jpg": true, ".jpeg": true, ".png": true, ".webp": true,
	".gif": true, ".bmp": true, ".tiff": true, ".tif": true,
	".heic": true, ".heif": true, ".avif": true,
}

var SupportedVideoExts = map[string]bool{
	".mp4": true, ".mov": true, ".avi": true, ".mkv": true,
	".wmv": true, ".flv": true, ".webm": true, ".m4v": true,
	".3gp": true, ".ts": true,
}

var AnimatedImageExts = map[string]bool{
	".gif": true, ".webp": true, ".apng": true,
}

var ExtToMimeType = map[string]string{
	".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png",
	".webp": "image/webp", ".gif": "image/gif", ".bmp": "image/bmp",
	".tiff": "image/tiff", ".tif": "image/tiff", ".heic": "image/heic",
	".heif": "image/heif", ".avif": "image/avif",
	".mp4": "video/mp4", ".mov": "video/quicktime", ".avi": "video/x-msvideo",
	".mkv": "video/x-matroska", ".wmv": "video/x-ms-wmv", ".flv": "video/x-flv",
	".webm": "video/webm", ".m4v": "video/x-m4v", ".3gp": "video/3gpp", ".ts": "video/mp2t",
}

func IsSupportedExt(ext string) bool {
	ext = strings.ToLower(ext)
	return SupportedImageExts[ext] || SupportedVideoExts[ext]
}

func IsVideoExt(ext string) bool {
	return SupportedVideoExts[strings.ToLower(ext)]
}

func IsAnimatedExt(ext string) bool {
	return AnimatedImageExts[strings.ToLower(ext)]
}

func MimeTypeForExt(ext string) string {
	if mime, ok := ExtToMimeType[strings.ToLower(ext)]; ok {
		return mime
	}
	return "application/octet-stream"
}

func RelativePath(path string) (string, bool) {
	path = filepath.Clean(filepath.FromSlash(strings.TrimSpace(path)))
	return path, path != "." && filepath.IsLocal(path)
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
			if r, err := filepath.Rel(root, candidate); err == nil && !strings.HasPrefix(r, "..") {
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
