// Package repository 提供 Gallery CLI 媒体资产摄入、删除、编辑与刷新所需的数据库操作。
package repository

import (
	"context"
	"database/sql"
	"errors"

	"github.com/google/uuid"

	"monarch/gizmos/internal/gallery/model"
	"monarch/internal/dbutil"
	"monarch/internal/repository/ai_repo"
	"monarch/internal/service/db"
)

// Repository 封装 Gallery CLI 对 media_assets 及关联 AI 表的读写。
type Repository struct{}

// ErrAssetChanged 表示执行删除或编辑写回时目标媒体记录已被并发修改。
var ErrAssetChanged = errors.New("媒体在执行期间已变更，请重新执行")

// NewRepository 创建 Gallery CLI 数据访问实例。
func NewRepository() *Repository {
	return &Repository{}
}

const (
	// assetColumns 媒体资产的读取列清单（顺序与 scanAssets 一致）。
	assetColumns = `id, created_at, updated_at, captured_at, file_path, thumb_path,
	preview_path, hash, size_bytes, mime_type, is_deleted, sync_count, group_id, edit_params`
	queryChunk = 200
)

// HashExists 检查给定 SHA-256 内容哈希是否已存在于媒体库中。
func (r *Repository) HashExists(ctx context.Context, hash []byte) (bool, error) {
	var exists bool
	err := db.Read().QueryRowContext(ctx,
		`SELECT EXISTS(SELECT 1 FROM media_assets WHERE hash = ?)`,
		hash,
	).Scan(&exists)
	return exists, err
}

// BatchInsertMediaAssets 批量插入媒体资产（单事务提交，调用方已按 batch 分段）。
func (r *Repository) BatchInsertMediaAssets(ctx context.Context, assets []*model.MediaAsset) error {
	if len(assets) == 0 {
		return nil
	}

	return db.Tx(ctx, func(tx *sql.Tx) error {
		stmt, err := tx.PrepareContext(ctx, `
		INSERT INTO media_assets (
			id, captured_at, file_path, thumb_path, preview_path,
			hash, size_bytes, mime_type, is_deleted, sync_count, group_id, edit_params
		) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`)
		if err != nil {
			return err
		}
		defer stmt.Close()

		for _, asset := range assets {
			if _, err := stmt.ExecContext(ctx,
				asset.ID, dbutil.TS(asset.CapturedAt), asset.FilePath, asset.ThumbPath,
				asset.PreviewPath, asset.Hash, asset.SizeBytes, asset.MimeType, asset.IsDeleted,
				asset.SyncCount, asset.GroupID, asset.EditParams,
			); err != nil {
				return err
			}
		}
		return nil
	})
}

// scanAssets 按 assetColumns 顺序扫描结果集（时间列存本地时间文本）。
func scanAssets(rows *sql.Rows) ([]*model.MediaAsset, error) {
	var assets []*model.MediaAsset
	for rows.Next() {
		asset := &model.MediaAsset{}
		var createdAt, updatedAt, capturedAt string
		err := rows.Scan(
			&asset.ID,
			&createdAt,
			&updatedAt,
			&capturedAt,
			&asset.FilePath,
			&asset.ThumbPath,
			&asset.PreviewPath,
			&asset.Hash,
			&asset.SizeBytes,
			&asset.MimeType,
			&asset.IsDeleted,
			&asset.SyncCount,
			&asset.GroupID,
			&asset.EditParams,
		)
		if err != nil {
			return nil, err
		}
		asset.CreatedAt = dbutil.Time(createdAt)
		asset.UpdatedAt = dbutil.Time(updatedAt)
		asset.CapturedAt = dbutil.Time(capturedAt)
		assets = append(assets, asset)
	}
	return assets, rows.Err()
}

func queryAssets(ctx context.Context, query string, args ...any) ([]*model.MediaAsset, error) {
	rows, err := db.Read().QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	return scanAssets(rows)
}

// GetDeletedAssets 读取全部已标记软删除（is_deleted = 1）的媒体资产。
func (r *Repository) GetDeletedAssets(ctx context.Context) ([]*model.MediaAsset, error) {
	return queryAssets(ctx, `SELECT `+assetColumns+` FROM media_assets WHERE is_deleted = 1`)
}

// GetGroupedAssetsByLeads 批量查询被捆绑到给定主文件的资产，按主文件 ID 分组。
func (r *Repository) GetGroupedAssetsByLeads(ctx context.Context, leadIDs []uuid.UUID) (map[uuid.UUID][]*model.MediaAsset, error) {
	grouped := make(map[uuid.UUID][]*model.MediaAsset)
	for start := 0; start < len(leadIDs); start += queryChunk {
		chunk := leadIDs[start:min(start+queryChunk, len(leadIDs))]
		rows, err := queryAssets(ctx,
			`SELECT `+assetColumns+` FROM media_assets WHERE group_id IN (`+dbutil.Placeholders(len(chunk))+`)`,
			dbutil.Args(chunk)...)
		if err != nil {
			return nil, err
		}
		for _, a := range rows {
			if a.GroupID != nil {
				grouped[*a.GroupID] = append(grouped[*a.GroupID], a)
			}
		}
	}
	return grouped, nil
}

// BatchDeleteAssetRecords 在单事务内校验快照未漂移后批量删除媒体记录，并同步刷新受影响的人物分组统计。
func (r *Repository) BatchDeleteAssetRecords(ctx context.Context, assets []*model.MediaAsset) error {
	if len(assets) == 0 {
		return nil
	}
	return db.Tx(ctx, func(tx *sql.Tx) error {
		ids := make([]uuid.UUID, 0, len(assets))
		for _, asset := range assets {
			var unchanged bool
			if err := tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM media_assets
				WHERE id = ? AND hash = ? AND file_path = ? AND is_deleted = ? AND group_id IS ?)`,
				asset.ID, asset.Hash, asset.FilePath, asset.IsDeleted, asset.GroupID).Scan(&unchanged); err != nil {
				return err
			}
			if !unchanged {
				return ErrAssetChanged
			}
			ids = append(ids, asset.ID)
		}
		personIDs, err := ai_repo.PersonIDsForMedia(ctx, tx, ids)
		if err != nil {
			return err
		}
		for start := 0; start < len(ids); start += queryChunk {
			chunk := ids[start:min(start+queryChunk, len(ids))]
			if _, err := tx.ExecContext(ctx,
				`DELETE FROM media_assets WHERE id IN (`+dbutil.Placeholders(len(chunk))+`)`,
				dbutil.Args(chunk)...); err != nil {
				return err
			}
		}
		return ai_repo.RefreshPersonsAfterFaceRemoval(ctx, tx, personIDs)
	})
}

// HasMatchingMedia 流式扫描媒体记录校验目录绑定，命中首条后即停止，避免全表载入内存。
func (r *Repository) HasMatchingMedia(ctx context.Context, match func(filePath string, hash []byte) bool) (empty bool, matched bool, err error) {
	rows, err := db.Read().QueryContext(ctx,
		`SELECT file_path, hash FROM media_assets ORDER BY is_deleted ASC, file_path, id`)
	if err != nil {
		return false, false, err
	}
	defer rows.Close()

	empty = true
	for rows.Next() {
		empty = false
		var filePath string
		var hash []byte
		if err := rows.Scan(&filePath, &hash); err != nil {
			return false, false, err
		}
		if match(filePath, hash) {
			return false, true, nil
		}
	}
	return empty, false, rows.Err()
}

// GetActiveAssets 按路径与 ID 升序读取全部未删除媒体资产。
func (r *Repository) GetActiveAssets(ctx context.Context) ([]*model.MediaAsset, error) {
	return queryAssets(ctx, `SELECT `+assetColumns+` FROM media_assets WHERE is_deleted = 0 ORDER BY file_path, id`)
}

// UpdateDerivatives 在文件路径未变化的前提下回写媒体的缩略图与预览图路径。
func (r *Repository) UpdateDerivatives(ctx context.Context, asset *model.MediaAsset) error {
	_, err := db.Exec(ctx, `
		UPDATE media_assets SET
			thumb_path   = ?,
			preview_path = ?
		WHERE id = ? AND file_path = ?
	`, asset.ThumbPath, asset.PreviewPath, asset.ID, asset.FilePath)
	return err
}

// GetEditedAssets 获取所有有编辑参数且未删除的媒体资产
func (r *Repository) GetEditedAssets(ctx context.Context) ([]*model.MediaAsset, error) {
	return queryAssets(ctx, `SELECT `+assetColumns+
		` FROM media_assets WHERE edit_params IS NOT NULL AND is_deleted = 0 ORDER BY file_path, id`)
}

// UpdateAssetAfterEdit 编辑后更新资产并清理过期 AI 产物与任务记录，使后续 AI 扫描基于新图重算。
func (r *Repository) UpdateAssetAfterEdit(ctx context.Context, asset, original *model.MediaAsset) error {
	return db.Tx(ctx, func(tx *sql.Tx) error {
		result, err := tx.ExecContext(ctx, `
			UPDATE media_assets SET
				updated_at   = ?,
				file_path    = ?,
				thumb_path   = ?,
				preview_path = ?,
				hash         = ?,
				size_bytes   = ?,
				mime_type    = ?,
				edit_params  = NULL
			WHERE id = ? AND hash = ? AND edit_params = ? AND file_path = ? AND is_deleted = 0
		`,
			dbutil.TS(asset.UpdatedAt),
			asset.FilePath,
			asset.ThumbPath,
			asset.PreviewPath,
			asset.Hash,
			asset.SizeBytes,
			asset.MimeType,
			asset.ID,
			original.Hash, original.EditParams, original.FilePath,
		)
		if err := checkAssetUpdate(result, err); err != nil {
			return err
		}
		for _, stmt := range []string{
			`DELETE FROM media_ai_tags WHERE media_id = ?`,
			`DELETE FROM media_ai WHERE media_id = ?`,
			`DELETE FROM embeddings WHERE media_id = ?`,
			`DELETE FROM jobs WHERE media_id = ?`,
			`DELETE FROM deletion_candidates WHERE media_id = ?`,
			`DELETE FROM faces WHERE media_id = ? AND person_id IS NULL`,
		} {
			if _, err := tx.ExecContext(ctx, stmt, asset.ID); err != nil {
				return err
			}
		}
		// 保留已归组人脸的特征与归属，旧坐标等待重检替换。
		_, err = tx.ExecContext(ctx, `UPDATE faces SET bbox = '[]' WHERE media_id = ?`, asset.ID)
		return err
	})
}

// ClearEditParams 仅清除指定资产的 edit_params（用于"无操作编辑"场景，不触碰任何文件）
func (r *Repository) ClearEditParams(ctx context.Context, asset *model.MediaAsset) error {
	result, err := db.Exec(ctx, `
		UPDATE media_assets SET
			updated_at  = strftime('%Y-%m-%d %H:%M:%f', 'now', 'localtime'),
			edit_params = NULL
		WHERE id = ? AND hash = ? AND edit_params = ? AND is_deleted = 0
	`, asset.ID, asset.Hash, asset.EditParams)
	return checkAssetUpdate(result, err)
}

func checkAssetUpdate(result sql.Result, err error) error {
	if err != nil {
		return err
	}
	count, err := result.RowsAffected()
	if err == nil && count != 1 {
		return ErrAssetChanged
	}
	return err
}
