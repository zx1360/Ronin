// Package scanner 负责扫描原始媒体目录、计算内容哈希并提取拍摄时间等元信息。
package scanner

import (
	"context"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/rwcarlsen/goexif/exif"

	"monarch/gizmos/internal/gallery/model"
	"monarch/internal/galleryfs"
)

// Scanner 递归遍历指定根目录并提取受支持媒体文件的基础元信息。
type Scanner struct {
	rootDir string
}

// NewScanner 创建指向 rootDir 的媒体目录扫描器。
func NewScanner(rootDir string) *Scanner {
	return &Scanner{rootDir: rootDir}
}

// ScanDir 异步递归遍历根目录，流式输出受支持扩展名的文件路径与遍历错误，随 ctx 取消及时退出。
func (s *Scanner) ScanDir(ctx context.Context) (<-chan string, <-chan error) {
	pathChan := make(chan string, 100)
	errChan := make(chan error, 10)

	go func() {
		defer close(pathChan)
		defer close(errChan)

		err := filepath.WalkDir(s.rootDir, func(path string, d fs.DirEntry, err error) error {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			if err != nil {
				select {
				case errChan <- fmt.Errorf("访问路径 %s 失败: %w", path, err):
					return nil
				case <-ctx.Done():
					return ctx.Err()
				}
			}
			if d.IsDir() {
				return nil
			}
			if galleryfs.IsSupportedExt(filepath.Ext(path)) {
				select {
				case pathChan <- path:
				case <-ctx.Done():
					return ctx.Err()
				}
			}
			return nil
		})

		if err != nil && ctx.Err() == nil {
			select {
			case errChan <- fmt.Errorf("遍历目录失败: %w", err):
			case <-ctx.Done():
			}
		}
	}()

	return pathChan, errChan
}

// ExtractFileInfo 读取单个文件的大小、SHA-256 哈希、MIME 类型与拍摄时间。
func (s *Scanner) ExtractFileInfo(filePath string) (*model.FileInfo, error) {
	stat, err := os.Stat(filePath)
	if err != nil {
		return nil, fmt.Errorf("获取文件信息失败: %w", err)
	}

	ext := strings.ToLower(filepath.Ext(filePath))
	hash, err := galleryfs.HashFile(filePath)
	if err != nil {
		return nil, fmt.Errorf("计算文件哈希失败: %w", err)
	}

	return &model.FileInfo{
		FileName:   filepath.Base(filePath),
		Extension:  ext,
		SizeBytes:  stat.Size(),
		Hash:       hash,
		MimeType:   galleryfs.MimeTypeForExt(ext),
		CapturedAt: s.extractCapturedAt(filePath, stat),
		IsVideo:    galleryfs.IsVideoExt(ext),
		IsAnimated: galleryfs.IsAnimatedExt(ext),
	}, nil
}

// 优先级: EXIF 拍摄时间 > min(修改时间, 创建时间)
func (s *Scanner) extractCapturedAt(filePath string, stat os.FileInfo) time.Time {
	ext := strings.ToLower(filepath.Ext(filePath))
	if galleryfs.SupportedImageExts[ext] {
		if exifTime, err := s.extractExifTime(filePath); err == nil && !exifTime.IsZero() {
			return exifTime
		}
	}

	modTime := stat.ModTime()
	createTime := getCreationTime(stat)
	if createTime.Before(modTime) && !createTime.IsZero() {
		return createTime
	}
	return modTime
}

// extractExifTime 从 EXIF 数据提取拍摄时间
func (s *Scanner) extractExifTime(filePath string) (time.Time, error) {
	file, err := os.Open(filePath)
	if err != nil {
		return time.Time{}, err
	}
	defer file.Close()

	x, err := exif.Decode(file)
	if err != nil {
		return time.Time{}, err
	}

	dt, err := x.DateTime()
	if err == nil {
		return dt, nil
	}

	return time.Time{}, err
}
