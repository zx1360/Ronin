// Package gallery_repo 提供画廊媒体资产、标签树、标注变更及主库标识的数据访问。
package gallery_repo

// 本文件负责媒体资产的多维查询、/batch 筛选排序条件构造、存储统计与画廊总览聚合。

import (
	"context"
	"database/sql"
	"fmt"
	"strings"
	"time"

	"github.com/google/uuid"

	"monarch/internal/dbutil"
	"monarch/internal/model"
	"monarch/internal/service/db"
)

// mediaAssetColumnList 与 scanMediaAssets 字段顺序一一对应。
var mediaAssetColumnList = []string{
	"id", "created_at", "updated_at", "captured_at", "file_path",
	"thumb_path", "preview_path", "hash", "size_bytes", "mime_type",
	"is_deleted", "sync_count", "group_id", "COALESCE(message, '')", "edit_params",
}

func mediaAssetColumns(alias string) string {
	if alias == "" {
		return strings.Join(mediaAssetColumnList, ", ")
	}
	parts := make([]string, len(mediaAssetColumnList))
	for i, col := range mediaAssetColumnList {
		if strings.Contains(col, "message") {
			parts[i] = strings.Replace(col, "message", alias+".message", 1)
			continue
		}
		parts[i] = alias + "." + col
	}
	return strings.Join(parts, ", ")
}

var mediaSortFields = map[string]bool{
	"captured_at": true,
	"sync_count":  true,
	"size_bytes":  true,
	"file_path":   true,
}

// IsValidSortField 判断排序字段是否位于媒体查询允许的白名单内。
func IsValidSortField(field string) bool { return mediaSortFields[field] }

func scanMediaAssets(rows *sql.Rows) ([]model.MediaAsset, error) {
	assets := []model.MediaAsset{}
	for rows.Next() {
		var asset model.MediaAsset
		if err := rows.Scan(
			&asset.ID, &asset.CreatedAt, &asset.UpdatedAt, &asset.CapturedAt,
			&asset.FilePath, &asset.ThumbPath, &asset.PreviewPath,
			&asset.Hash, &asset.SizeBytes, &asset.MimeType,
			&asset.IsDeleted, &asset.SyncCount, &asset.GroupID,
			&asset.Message, &asset.EditParams,
		); err != nil {
			return nil, fmt.Errorf("扫描媒体资产行失败: %w", err)
		}
		assets = append(assets, asset)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历媒体资产结果集失败: %w", err)
	}
	return assets, nil
}

func inClause(ids []uuid.UUID) (string, []any) {
	return "IN (" + dbutil.Placeholders(len(ids)) + ")", dbutil.Args(ids)
}

func mimeCondition(column, mimeType string) (string, any) {
	if strings.Contains(mimeType, "/") {
		return column + " = ?", mimeType
	}
	return column + " LIKE ?", mimeType + "/%"
}

// StorageStats 画廊媒体库的聚合存储统计（由 media_assets 直接得出，免全盘遍历）。
type StorageStats struct {
	MediaFiles   int64
	MediaBytes   int64
	DeletedFiles int64
	DeletedBytes int64
	DBError      string
}

// GetStorageStats 从 media_assets 聚合未删除与已软删除媒体的文件数与总字节数；异常时写入 DBError。
func GetStorageStats(ctx context.Context) StorageStats {
	var stats StorageStats
	pool := db.Read()
	if pool == nil {
		stats.DBError = "database pool is nil"
		return stats
	}
	err := pool.QueryRowContext(ctx, `
		SELECT
			COUNT(*) FILTER (WHERE NOT is_deleted),
			COALESCE(SUM(size_bytes) FILTER (WHERE NOT is_deleted), 0),
			COUNT(*) FILTER (WHERE is_deleted),
			COALESCE(SUM(size_bytes) FILTER (WHERE is_deleted), 0)
		FROM media_assets
	`).Scan(&stats.MediaFiles, &stats.MediaBytes, &stats.DeletedFiles, &stats.DeletedBytes)
	if err != nil {
		stats.DBError = err.Error()
	}
	return stats
}

// buildBatchWhereClause 构建 /batch 的 WHERE 条件；日期使用定宽文本区间以命中 captured_at 索引。
func buildBatchWhereClause(params model.BatchQueryParams) (string, []any) {
	conditions := []string{"is_deleted = 0"}
	args := []any{}

	if params.MimeType != "" {
		cond, value := mimeCondition("mime_type", params.MimeType)
		conditions = append(conditions, cond)
		args = append(args, value)
	}

	if params.Year > 0 {
		var start, end time.Time
		switch {
		case params.Month > 0 && params.Day > 0:
			start = time.Date(params.Year, time.Month(params.Month), params.Day, 0, 0, 0, 0, time.UTC)
			end = start.AddDate(0, 0, 1)
		case params.Month > 0:
			start = time.Date(params.Year, time.Month(params.Month), 1, 0, 0, 0, 0, time.UTC)
			end = start.AddDate(0, 1, 0)
		default:
			start = time.Date(params.Year, 1, 1, 0, 0, 0, 0, time.UTC)
			end = start.AddDate(1, 0, 0)
		}
		conditions = append(conditions, "captured_at >= ? AND captured_at < ?")
		args = append(args, start.Format(time.DateOnly), end.Format(time.DateOnly))
	}

	return strings.Join(conditions, " AND "), args
}

func buildBatchOrderClause(params model.BatchQueryParams) string {
	primary := "sync_count"
	if mediaSortFields[params.SortBy] {
		primary = params.SortBy
	}
	order := "ASC"
	if upper := strings.ToUpper(params.SortOrder); upper == "DESC" || upper == "ASC" {
		order = upper
	}

	keys := []string{fmt.Sprintf("%s %s", primary, order)}
	if primary != "captured_at" {
		keys = append(keys, fmt.Sprintf("captured_at %s", order))
	}
	if mediaSortFields[params.SecondarySort] {
		for _, key := range keys {
			if strings.HasPrefix(key, params.SecondarySort+" ") {
				return strings.Join(append(keys, "id ASC"), ", ")
			}
		}
		keys = append(keys, fmt.Sprintf("%s %s", params.SecondarySort, order))
	}
	return strings.Join(append(keys, "id ASC"), ", ")
}

// FetchMediaAssetsWithParams 按 /batch 条件分页查询未删除媒体资产，供客户端批量整理与同步使用。
func FetchMediaAssetsWithParams(params model.BatchQueryParams) ([]model.MediaAsset, error) {
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	whereClause, args := buildBatchWhereClause(params)
	query := fmt.Sprintf(`
		SELECT %s FROM media_assets WHERE %s ORDER BY %s LIMIT ? OFFSET ?`,
		mediaAssetColumns(""), whereClause, buildBatchOrderClause(params))

	rows, err := db.Read().QueryContext(ctx, query, append(args, params.Limit, params.Offset)...)
	if err != nil {
		return nil, fmt.Errorf("查询媒体资产失败: %w", err)
	}
	defer rows.Close()
	return scanMediaAssets(rows)
}

// FetchGalleryOverview 聚合画廊总览统计（媒体计数与类型占比、同步次数分布、标签计数与按年分布）。
func FetchGalleryOverview() (*model.GalleryOverview, error) {
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	overview := &model.GalleryOverview{}
	pool := db.Read()

	err := pool.QueryRowContext(ctx, `
		SELECT
			COUNT(*),
			COALESCE(SUM(CASE WHEN mime_type LIKE 'image/%' THEN 1 ELSE 0 END), 0),
			COALESCE(SUM(CASE WHEN mime_type LIKE 'video/%' THEN 1 ELSE 0 END), 0),
			COALESCE(SUM(size_bytes), 0),
			COALESCE(MIN(sync_count), 0),
			COALESCE(MAX(sync_count), 0),
			COALESCE(AVG(sync_count), 0),
			COALESCE(CAST(strftime('%Y', MIN(captured_at)) AS INTEGER), 0),
			COALESCE(CAST(strftime('%Y', MAX(captured_at)) AS INTEGER), 0)
		FROM media_assets
		WHERE is_deleted = 0
	`).Scan(
		&overview.TotalMedia, &overview.ImageCount, &overview.VideoCount, &overview.TotalSize,
		&overview.SyncStats.MinSyncCount, &overview.SyncStats.MaxSyncCount, &overview.SyncStats.AvgSyncCount,
		&overview.MinYear, &overview.MaxYear,
	)
	if err != nil {
		return nil, fmt.Errorf("查询媒体统计失败: %w", err)
	}
	if overview.TotalMedia > 0 {
		overview.ImageRatio = float64(overview.ImageCount) / float64(overview.TotalMedia)
		overview.VideoRatio = float64(overview.VideoCount) / float64(overview.TotalMedia)
	}

	if err := pool.QueryRowContext(ctx, `
		SELECT
			(SELECT COUNT(*) FROM tags),
			(SELECT COUNT(*) FROM tags WHERE parent_id IS NULL),
			(SELECT COUNT(*) FROM media_tag_links)
	`).Scan(&overview.TotalTags, &overview.RootTags, &overview.TotalLinks); err != nil {
		return nil, fmt.Errorf("查询标签统计失败: %w", err)
	}

	rows, err := pool.QueryContext(ctx, `
		SELECT CAST(strftime('%Y', captured_at) AS INTEGER) AS year, COUNT(*)
		FROM media_assets
		WHERE is_deleted = 0 AND captured_at IS NOT NULL
		GROUP BY year
		ORDER BY year DESC
	`)
	if err != nil {
		return nil, fmt.Errorf("查询年份统计失败: %w", err)
	}
	defer rows.Close()

	for rows.Next() {
		var item model.YearStatItem
		if err := rows.Scan(&item.Year, &item.MediaCount); err != nil {
			return nil, fmt.Errorf("扫描年份统计失败: %w", err)
		}
		overview.YearStats = append(overview.YearStats, item)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历年份统计失败: %w", err)
	}
	return overview, nil
}

// FetchMediaAssetByID 按 ID 查询单条媒体资产；未找到时返回 (nil, nil)。
func FetchMediaAssetByID(id uuid.UUID) (*model.MediaAsset, error) {
	assets, err := FetchMediaAssetsByIDs(context.Background(), []uuid.UUID{id})
	if err != nil || len(assets) == 0 {
		return nil, err
	}
	return &assets[0], nil
}

// FetchMediaAssetsByIDs 批量按 ID 读取媒体资产，按 captured_at 升序返回。
func FetchMediaAssetsByIDs(ctx context.Context, ids []uuid.UUID) ([]model.MediaAsset, error) {
	if len(ids) == 0 {
		return []model.MediaAsset{}, nil
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()

	clause, args := inClause(ids)
	rows, err := db.Read().QueryContext(ctx, fmt.Sprintf(
		`SELECT %s FROM media_assets WHERE id %s ORDER BY captured_at ASC, id ASC`,
		mediaAssetColumns(""), clause), args...)
	if err != nil {
		return nil, fmt.Errorf("查询媒体资产失败: %w", err)
	}
	defer rows.Close()
	return scanMediaAssets(rows)
}

func buildMediaOrderClause(params model.MediaQueryParams) string {
	field := "m.captured_at"
	if mediaSortFields[params.SortBy] {
		field = "m." + params.SortBy
	}
	order := "DESC"
	if strings.EqualFold(params.SortOrder, "asc") {
		order = "ASC"
	}
	return fmt.Sprintf("%s %s, m.id ASC", field, order)
}

// FetchMediaAssetsByQuery 按多维条件分页查询媒体资产，同时返回当前页媒体的标签关联与命中总数。
func FetchMediaAssetsByQuery(ctx context.Context, params model.MediaQueryParams) ([]model.MediaAsset, []model.MediaTagLink, int, error) {
	conditions := []string{}
	args := []any{}

	if params.OnlyDeleted {
		conditions = append(conditions, "m.is_deleted = 1")
	} else if !params.IncludeDeleted {
		conditions = append(conditions, "m.is_deleted = 0")
	}
	if params.MimeType != "" {
		cond, value := mimeCondition("m.mime_type", params.MimeType)
		conditions = append(conditions, cond)
		args = append(args, value)
	}
	if params.CapturedBefore != "" {
		conditions = append(conditions, "m.captured_at < ?")
		args = append(args, params.CapturedBefore)
	}
	if ids := parseUUIDList(params.IDs); len(ids) > 0 {
		clause, values := inClause(ids)
		conditions = append(conditions, "m.id "+clause)
		args = append(args, values...)
	}
	if tagIDs := parseUUIDList(params.TagIDs); len(tagIDs) > 0 {
		if params.IncludeDescendants {
			expanded, err := ExpandTagIDs(tagIDs)
			if err != nil {
				return nil, nil, 0, err
			}
			tagIDs = expanded
		}
		clause, values := inClause(tagIDs)
		conditions = append(conditions, fmt.Sprintf(
			`m.id IN (SELECT l.media_id FROM media_tag_links l WHERE l.tag_id %s)`, clause))
		args = append(args, values...)
	}
	if params.Untagged {
		conditions = append(conditions, "m.id NOT IN (SELECT media_id FROM media_tag_links)")
	}
	if tags := parseTextList(params.VLMTags); len(tags) > 0 {
		conditions = append(conditions, fmt.Sprintf(
			`m.id IN (SELECT t.media_id FROM media_ai_tags t WHERE t.tag IN (%s))`,
			dbutil.Placeholders(len(tags))))
		args = append(args, dbutil.Args(tags)...)
	}

	where := "TRUE"
	if len(conditions) > 0 {
		where = strings.Join(conditions, " AND ")
	}

	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()

	var total int
	if err := db.Read().QueryRowContext(ctx,
		fmt.Sprintf(`SELECT COUNT(*) FROM media_assets m WHERE %s`, where), args...).Scan(&total); err != nil {
		return nil, nil, 0, fmt.Errorf("统计媒体资产失败: %w", err)
	}

	listQuery := fmt.Sprintf(`
		SELECT %s FROM media_assets m WHERE %s ORDER BY %s LIMIT ? OFFSET ?`,
		mediaAssetColumns("m"), where, buildMediaOrderClause(params))

	rows, err := db.Read().QueryContext(ctx, listQuery, append(args, params.Limit, params.Offset)...)
	if err != nil {
		return nil, nil, 0, fmt.Errorf("查询媒体资产失败: %w", err)
	}
	defer rows.Close()

	assets, err := scanMediaAssets(rows)
	if err != nil {
		return nil, nil, 0, err
	}

	mediaIDs := make([]uuid.UUID, len(assets))
	for i, asset := range assets {
		mediaIDs[i] = asset.ID
	}
	links, err := fetchMediaTagLinks(ctx, mediaIDs)
	if err != nil {
		return nil, nil, 0, err
	}
	return assets, links, total, nil
}

func parseUUIDList(raw string) []uuid.UUID {
	parts := dbutil.SplitCSV(raw)
	if len(parts) == 0 {
		return nil
	}
	result := make([]uuid.UUID, 0, len(parts))
	for _, part := range parts {
		if id, err := uuid.Parse(part); err == nil {
			result = append(result, id)
		}
	}
	return result
}

func parseTextList(raw string) []string {
	parts := dbutil.SplitCSV(raw)
	result := make([]string, 0, len(parts))
	seen := make(map[string]bool, len(parts))
	for _, part := range parts {
		if !seen[part] {
			seen[part] = true
			result = append(result, part)
		}
	}
	return result
}

func uniqueUUIDs(ids []uuid.UUID) []uuid.UUID {
	seen := make(map[uuid.UUID]bool, len(ids))
	result := make([]uuid.UUID, 0, len(ids))
	for _, id := range ids {
		if !seen[id] {
			seen[id] = true
			result = append(result, id)
		}
	}
	return result
}
