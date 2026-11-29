// Package model 定义媒体文件相关的数据结构
package model

import (
	"time"

	"github.com/google/uuid"

	"monarch/internal/galleryfs"
)

// MediaAsset 媒体文件实体，对应数据库 media_assets 表
type MediaAsset struct {
	ID          uuid.UUID  `json:"id"`
	CreatedAt   time.Time  `json:"created_at"`
	UpdatedAt   time.Time  `json:"updated_at"`
	CapturedAt  time.Time  `json:"captured_at"`  // 文件日期（优先级: EXIF > 修改时间 > 创建时间）
	FilePath    string     `json:"file_path"`    // 存储中的相对路径
	ThumbPath   *string    `json:"thumb_path"`   // 缩略图相对路径
	PreviewPath *string    `json:"preview_path"` // 预览图相对路径
	Hash        []byte     `json:"hash"`         // SHA-256 哈希
	SizeBytes   int64      `json:"size_bytes"`   // 文件大小
	MimeType    *string    `json:"mime_type"`    // MIME 类型
	IsDeleted   bool       `json:"is_deleted"`   // 是否已删除
	SyncCount   int        `json:"sync_count"`   // 同步次数
	GroupID     *uuid.UUID `json:"group_id"`     // 捆绑组主文件 ID
	EditParams  *string    `json:"edit_params"`  // 编辑参数 JSON
}

// FileInfo 文件扫描时的临时信息结构
type FileInfo struct {
	FileName   string    // 文件名
	Extension  string    // 扩展名（小写，含点）
	SizeBytes  int64     // 文件大小
	Hash       []byte    // SHA-256 哈希
	MimeType   string    // MIME 类型
	CapturedAt time.Time // 文件日期
	IsVideo    bool      // 是否为视频
	IsAnimated bool      // 是否为动态图（如 GIF）
}

func IsSupportedFile(ext string) bool { return galleryfs.IsSupportedExt(ext) }
func IsVideo(ext string) bool         { return galleryfs.IsVideoExt(ext) }
func IsAnimatedImage(ext string) bool { return galleryfs.IsAnimatedExt(ext) }
func GetMimeType(ext string) string   { return galleryfs.MimeTypeForExt(ext) }
