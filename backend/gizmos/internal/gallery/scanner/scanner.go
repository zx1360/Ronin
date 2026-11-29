// Package scanner 负责文件扫描、哈希计算和元信息提取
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

type Scanner struct {
	rootDir string
}

func NewScanner(rootDir string) *Scanner {
	return &Scanner{rootDir: rootDir}
}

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
			if model.IsSupportedFile(filepath.Ext(path)) {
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
		MimeType:   model.GetMimeType(ext),
		CapturedAt: s.extractCapturedAt(filePath, stat),
		IsVideo:    model.IsVideo(ext),
		IsAnimated: model.IsAnimatedImage(ext),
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
