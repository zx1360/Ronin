// Package model 定义服务端领域模型、API 请求响应结构及跨层复用的时间与年份编解码类型。
package model

import (
	"encoding/json"
	"strings"
	"time"

	"github.com/google/uuid"

	"monarch/internal/dbutil"
)

// FlexTime 包装 time.Time，JSON 侧兼容多种时间格式（客户端序列化格式不统一）。
type FlexTime time.Time

// UnmarshalJSON 解析多种客户端时间格式；空串与 null 保持零值。
func (ft *FlexTime) UnmarshalJSON(data []byte) error {
	s := strings.Trim(string(data), "\"")
	if s == "null" || s == "" {
		return nil
	}

	formats := []string{
		time.RFC3339Nano,
		time.RFC3339,
		"2006-01-02T15:04:05.999999999",
		"2006-01-02T15:04:05.999999",
		"2006-01-02T15:04:05",
		"2006-01-02 15:04:05",
		"2006-01-02",
	}

	var err error
	var t time.Time
	for _, format := range formats {
		t, err = time.Parse(format, s)
		if err == nil {
			*ft = FlexTime(t)
			return nil
		}
	}
	return err
}

func (ft FlexTime) MarshalJSON() ([]byte, error) {
	t := time.Time(ft)
	if t.IsZero() {
		return []byte("null"), nil
	}
	return []byte("\"" + t.Format(time.RFC3339Nano) + "\""), nil
}

// Scan 从 SQLite 本地时间文本或 time.Time 读取时间。
func (ft *FlexTime) Scan(value interface{}) error {
	switch v := value.(type) {
	case nil:
		*ft = FlexTime(time.Time{})
	case time.Time:
		*ft = FlexTime(v)
	case string:
		t, err := dbutil.ParseTS(v)
		if err != nil {
			return err
		}
		*ft = FlexTime(t)
	case []byte:
		t, err := dbutil.ParseTS(string(v))
		if err != nil {
			return err
		}
		*ft = FlexTime(t)
	}
	return nil
}

func (ft FlexTime) Time() time.Time { return time.Time(ft) }

// Value 将时间序列化为 SQLite 本地时间文本；零值写 NULL。
func (ft FlexTime) Value() (interface{}, error) {
	t := time.Time(ft)
	if t.IsZero() {
		return nil, nil
	}
	return dbutil.TS(t), nil
}

// MediaAsset 对应数据库的 media_assets 表
type MediaAsset struct {
	ID          uuid.UUID  `json:"id"`
	CreatedAt   FlexTime   `json:"created_at"`
	UpdatedAt   FlexTime   `json:"updated_at"`
	CapturedAt  FlexTime   `json:"captured_at"`
	FilePath    string     `json:"file_path"`
	ThumbPath   *string    `json:"thumb_path"`
	PreviewPath *string    `json:"preview_path"`
	Hash        []byte     `json:"hash"`
	SizeBytes   int64      `json:"size_bytes"`
	MimeType    *string    `json:"mime_type"`
	IsDeleted   bool       `json:"is_deleted"`
	SyncCount   int        `json:"sync_count"`
	GroupID     *uuid.UUID `json:"group_id"`
	Message     string     `json:"message"`
	EditParams  *string    `json:"edit_params"`
}

// Tag 对应数据库的 tags 表（树状结构）
type Tag struct {
	ID         uuid.UUID  `json:"id"`
	CreatedAt  FlexTime   `json:"created_at"`
	UpdatedAt  FlexTime   `json:"updated_at"`
	Name       string     `json:"name"`
	ParentID   *uuid.UUID `json:"parent_id"`
	FullPath   string     `json:"full_path"`
	IsFavorite bool       `json:"is_favorite"`
	// MediaCount 该标签直接关联的未删除媒体数；仅 GET /API/gallery/tags 统计填充。
	MediaCount int `json:"media_count"`
}

// MediaTagLink 对应数据库的 media_tag_links 表。
type MediaTagLink struct {
	MediaID uuid.UUID `json:"media_id"`
	TagID   uuid.UUID `json:"tag_id"`
}

// BatchData 对应 GET /API/gallery/batch 的响应体。
type BatchData struct {
	MediaAssets   []MediaAsset   `json:"media_assets"`
	Tags          []Tag          `json:"tags"`
	MediaTagLinks []MediaTagLink `json:"media_tag_links"`
}

// TagCreateRequest 对应 POST /API/gallery/tags 请求体。
type TagCreateRequest struct {
	ID       *uuid.UUID `json:"id"`
	Name     string     `json:"name"`
	ParentID *uuid.UUID `json:"parent_id"`
}

// TagUpdateRequest 对应 PUT /API/gallery/tags/:id 请求体。
//
// 字段缺省即不修改；ParentID 显式传 null 表示移动到根级。
type TagUpdateRequest struct {
	Name       *string         `json:"name"`
	ParentID   json.RawMessage `json:"parent_id"`
	IsFavorite *bool           `json:"is_favorite"`
}

// TagDeleteResponse 对应 DELETE /API/gallery/tags/:id 响应体（含被级联删除的子孙标签）。
type TagDeleteResponse struct {
	DeletedIDs []uuid.UUID `json:"deleted_ids"`
}

// MediaQueryParams 对应 GET /API/gallery/media 查询参数。
type MediaQueryParams struct {
	TagIDs             string `form:"tag_ids"`             // 逗号分隔的标签 ID, 任一命中
	IncludeDescendants bool   `form:"include_descendants"` // 标签筛选是否包含子孙标签
	Untagged           bool   `form:"untagged"`            // 仅返回未打标签的媒体
	VLMTags            string `form:"vlm_tags"`            // 逗号分隔的 AI 标签, 任一命中（只读, 与人工标签无关）
	IncludeDeleted     bool   `form:"include_deleted"`     // 是否包含已软删除的媒体
	OnlyDeleted        bool   `form:"only_deleted"`        // 仅返回已软删除的媒体（优先级高于 include_deleted）
	MimeType           string `form:"mime_type"`           // image / video / image/jpeg
	CapturedBefore     string `form:"captured_before"`     // 不含该日，格式 YYYY-MM-DD
	IDs                string `form:"ids"`                 // 逗号分隔的媒体 ID, 指定则只查这些
	SortBy             string `form:"sort_by"`             // captured_at(默认) / sync_count / size_bytes / file_path
	SortOrder          string `form:"sort_order"`          // desc(默认) / asc
	Limit              int    `form:"limit"`               // 默认 60, 上限 1000
	Offset             int    `form:"offset"`
}

// MediaQueryResponse 对应 GET /API/gallery/media 响应体。
type MediaQueryResponse struct {
	MediaAssets   []MediaAsset   `json:"media_assets"`
	MediaTagLinks []MediaTagLink `json:"media_tag_links"`
	Total         int            `json:"total"`
}

// MediaTagsRequest 对应 PUT /API/gallery/media/:id/tags 请求体（全量替换该媒体的标签集合）。
type MediaTagsRequest struct {
	TagIDs []uuid.UUID `json:"tag_ids"`
}

// MediaTagsResponse 对应 PUT /API/gallery/media/:id/tags 响应体。
type MediaTagsResponse struct {
	MediaID uuid.UUID   `json:"media_id"`
	TagIDs  []uuid.UUID `json:"tag_ids"`
}

// MediaTagsBatchRequest 对应 POST /API/gallery/media/tags 请求体（多媒体的标签批量增删）。
type MediaTagsBatchRequest struct {
	MediaIDs     []uuid.UUID `json:"media_ids"`
	AddTagIDs    []uuid.UUID `json:"add_tag_ids"`
	RemoveTagIDs []uuid.UUID `json:"remove_tag_ids"`
}

// MediaPatchRequest 对应 PATCH /API/gallery/media 请求体。
//
// 除 MediaIDs 外均为"缺省即不修改"：
//   - Message 传空串表示清空（落库为 NULL）
//   - GroupID 传 null 表示解绑，传 UUID 表示捆绑到该主文件
//   - EditParams 传 null 表示清除，传 JSON 字符串/对象表示设置
//   - MarkProcessed 为 true 时 sync_count + 1（批次处理游标）
//   - RequestID 用于批次标记重试，同一媒体的最近请求不重复计数
type MediaPatchRequest struct {
	RequestID     *uuid.UUID      `json:"request_id"`
	MediaIDs      []uuid.UUID     `json:"media_ids"`
	IsDeleted     *bool           `json:"is_deleted"`
	Message       *string         `json:"message"`
	GroupID       json.RawMessage `json:"group_id"`
	EditParams    json.RawMessage `json:"edit_params"`
	MarkProcessed bool            `json:"mark_processed"`
}

// MediaPatchResponse 对应 PATCH /API/gallery/media 响应体（返回更新后的行，供客户端刷新缓存）。
type MediaPatchResponse struct {
	MediaAssets []MediaAsset `json:"media_assets"`
	RequestID   *uuid.UUID   `json:"request_id,omitempty"`
}

// GalleryOverview 对应 GET /API/gallery/overview 响应体。
type GalleryOverview struct {
	TotalMedia int            `json:"total_media"`
	ImageCount int            `json:"image_count"`
	VideoCount int            `json:"video_count"`
	ImageRatio float64        `json:"image_ratio"`
	VideoRatio float64        `json:"video_ratio"`
	TotalTags  int            `json:"total_tags"`
	RootTags   int            `json:"root_tags"`
	TotalLinks int            `json:"total_links"`
	TotalSize  int64          `json:"total_size"`
	MinYear    int            `json:"min_year"`
	MaxYear    int            `json:"max_year"`
	SyncStats  SyncStatsData  `json:"sync_stats"`
	YearStats  []YearStatItem `json:"year_stats"`
}

// SyncStatsData 汇总画廊媒体的处理次数（sync_count）分布。
type SyncStatsData struct {
	MinSyncCount int     `json:"min_sync_count"`
	MaxSyncCount int     `json:"max_sync_count"`
	AvgSyncCount float64 `json:"avg_sync_count"`
}

// YearStatItem 表示单个拍摄年份的媒体计数。
type YearStatItem struct {
	Year       int `json:"year"`
	MediaCount int `json:"media_count"`
}

// BatchQueryParams 对应 GET /API/gallery/batch 查询参数。
type BatchQueryParams struct {
	Limit         int    `form:"limit" json:"limit"`
	Offset        int    `form:"offset" json:"offset"`
	MimeType      string `form:"mime_type" json:"mime_type"`           // 空=全部, image, video, image/jpeg 等
	SortBy        string `form:"sort_by" json:"sort_by"`               // sync_count, captured_at, size_bytes, file_path
	SortOrder     string `form:"sort_order" json:"sort_order"`         // asc, desc
	Year          int    `form:"year" json:"year"`                     // 筛选年份, 0=不筛选
	Month         int    `form:"month" json:"month"`                   // 筛选月份, 0=不筛选 (需同时指定year)
	Day           int    `form:"day" json:"day"`                       // 筛选日期, 0=不筛选 (需同时指定year, month)
	SecondarySort string `form:"secondary_sort" json:"secondary_sort"` // 二次排序字段, 空=不进行二次排序
}
