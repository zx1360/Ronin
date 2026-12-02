// Package model 定义 Gallery CLI 媒体摄入、编辑与刷新流水线使用的数据结构。
package model

import (
	"time"

	"github.com/google/uuid"
)

// MediaAsset 媒体文件实体，对应数据库 media_assets 表。
type MediaAsset struct {
	ID          uuid.UUID  `json:"id"`
	CreatedAt   time.Time  `json:"created_at"`
	UpdatedAt   time.Time  `json:"updated_at"`
	CapturedAt  time.Time  `json:"captured_at"`  // 文件拍摄时间（优先级：EXIF > min(修改时间, 创建时间)）
	FilePath    string     `json:"file_path"`    // 相对 Media 目录的路径
	ThumbPath   *string    `json:"thumb_path"`   // 相对 Thumbs 目录的路径
	PreviewPath *string    `json:"preview_path"` // 相对 Preview 目录的路径
	Hash        []byte     `json:"hash"`         // SHA-256 哈希
	SizeBytes   int64      `json:"size_bytes"`   // 文件字节数
	MimeType    *string    `json:"mime_type"`    // MIME 类型
	IsDeleted   bool       `json:"is_deleted"`   // 软删除标记（待执行物理归档）
	SyncCount   int        `json:"sync_count"`   // 客户端已处理次数
	GroupID     *uuid.UUID `json:"group_id"`     // 捆绑组主文件 ID（nil 表示独立文件或组主）
	EditParams  *string    `json:"edit_params"`  // 待执行的图片裁剪/旋转或视频裁切参数 JSON
}

// FileInfo 扫描阶段采集的单个原始媒体元信息。
type FileInfo struct {
	FileName   string
	Extension  string // 小写且含前导点，如 ".jpg"
	SizeBytes  int64
	Hash       []byte
	MimeType   string
	CapturedAt time.Time
	IsVideo    bool
	IsAnimated bool
}
