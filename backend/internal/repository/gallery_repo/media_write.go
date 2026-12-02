package gallery_repo

// 媒体标签关联写入、媒体属性批量变更（分组、软删除、备注、编辑参数）与幂等已处理登记。

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"errors"
	"fmt"
	"sort"
	"strings"

	"github.com/google/uuid"

	"monarch/internal/model"
	"monarch/internal/service/db"
)

const linkInsertChunk = 200

type setBuilder struct {
	sets []string
	args []any
}

func (b *setBuilder) add(expr string, value any) {
	b.sets = append(b.sets, expr)
	b.args = append(b.args, value)
}

func (b *setBuilder) raw(expr string) { b.sets = append(b.sets, expr) }
func (b *setBuilder) isEmpty() bool   { return len(b.sets) == 0 }

func (b *setBuilder) build(table, where string, whereArgs ...any) (string, []any) {
	query := fmt.Sprintf("UPDATE %s SET %s WHERE %s", table, strings.Join(b.sets, ", "), where)
	return query, append(b.args, whereArgs...)
}

type rowQuerier interface {
	QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
}

// ReplaceMediaTags 在单事务内校验存在性并全量替换指定媒体的标签关联，返回去重后的标签 ID 列表。
func ReplaceMediaTags(mediaID uuid.UUID, tagIDs []uuid.UUID) ([]uuid.UUID, error) {
	unique := uniqueUUIDs(tagIDs)
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	err := db.Tx(ctx, func(tx *sql.Tx) error {
		if err := ensureMediaExist(ctx, tx, []uuid.UUID{mediaID}); err != nil {
			return err
		}
		if err := ensureTagsExist(ctx, tx, unique); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM media_tag_links WHERE media_id = ?`, mediaID); err != nil {
			return fmt.Errorf("清除旧标签关联失败: %w", err)
		}
		if len(unique) > 0 {
			if _, err := insertLinks(ctx, tx, []uuid.UUID{mediaID}, unique); err != nil {
				return fmt.Errorf("写入标签关联失败: %w", err)
			}
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return unique, nil
}

// AddRemoveMediaTags 在单事务内为多条媒体批量增删标签关联，返回实际删增的关联行数之和。
func AddRemoveMediaTags(mediaIDs, addTagIDs, removeTagIDs []uuid.UUID) (int64, error) {
	mediaIDs = uniqueUUIDs(mediaIDs)
	addTagIDs = uniqueUUIDs(addTagIDs)
	removeTagIDs = uniqueUUIDs(removeTagIDs)
	if len(mediaIDs) == 0 || (len(addTagIDs) == 0 && len(removeTagIDs) == 0) {
		return 0, nil
	}

	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	var affected int64
	err := db.Tx(ctx, func(tx *sql.Tx) error {
		if err := ensureMediaExist(ctx, tx, mediaIDs); err != nil {
			return err
		}
		if err := ensureTagsExist(ctx, tx, addTagIDs); err != nil {
			return err
		}
		if len(removeTagIDs) > 0 {
			mediaClause, mediaArgs := inClause(mediaIDs)
			tagClause, tagArgs := inClause(removeTagIDs)
			res, err := tx.ExecContext(ctx,
				`DELETE FROM media_tag_links WHERE media_id `+mediaClause+` AND tag_id `+tagClause,
				append(mediaArgs, tagArgs...)...)
			if err != nil {
				return fmt.Errorf("移除标签关联失败: %w", err)
			}
			n, _ := res.RowsAffected()
			affected += n
		}
		if len(addTagIDs) > 0 {
			n, err := insertLinks(ctx, tx, mediaIDs, addTagIDs)
			if err != nil {
				return fmt.Errorf("添加标签关联失败: %w", err)
			}
			affected += n
		}
		return nil
	})
	return affected, err
}

func insertLinks(ctx context.Context, tx *sql.Tx, mediaIDs, tagIDs []uuid.UUID) (int64, error) {
	type linkPair struct {
		mediaID, tagID uuid.UUID
	}
	all := make([]linkPair, 0, len(mediaIDs)*len(tagIDs))
	for _, mediaID := range mediaIDs {
		for _, tagID := range tagIDs {
			all = append(all, linkPair{mediaID, tagID})
		}
	}
	var total int64
	for start := 0; start < len(all); start += linkInsertChunk {
		chunk := all[start:min(start+linkInsertChunk, len(all))]
		pairs := make([]string, len(chunk))
		args := make([]any, 0, len(chunk)*2)
		for i, pair := range chunk {
			pairs[i] = "(?, ?)"
			args = append(args, pair.mediaID, pair.tagID)
		}
		res, err := tx.ExecContext(ctx,
			`INSERT INTO media_tag_links (media_id, tag_id) VALUES `+strings.Join(pairs, ", ")+
				` ON CONFLICT DO NOTHING`, args...)
		if err != nil {
			return total, err
		}
		n, _ := res.RowsAffected()
		total += n
	}
	return total, nil
}

func ensureMediaExist(ctx context.Context, q rowQuerier, ids []uuid.UUID) error {
	return ensureAllExist(ctx, q, "media_assets", ids, ErrMediaNotFound, "校验媒体失败")
}

func ensureTagsExist(ctx context.Context, q rowQuerier, ids []uuid.UUID) error {
	return ensureAllExist(ctx, q, "tags", ids, ErrTagNotFound, "校验标签失败")
}

func ensureAllExist(ctx context.Context, q rowQuerier, table string, ids []uuid.UUID, notFound error, errPrefix string) error {
	if len(ids) == 0 {
		return nil
	}
	clause, args := inClause(ids)
	var count int
	if err := q.QueryRowContext(ctx,
		"SELECT COUNT(*) FROM "+table+" WHERE id "+clause, args...).Scan(&count); err != nil {
		return fmt.Errorf("%s: %w", errPrefix, err)
	}
	if count != len(ids) {
		return notFound
	}
	return nil
}

// MediaPatch 描述一次批量更新媒体属性的补丁；仅非 nil 字段或显式 Clear/Mark 开关生效。
type MediaPatch struct {
	RequestID       *uuid.UUID
	MediaIDs        []uuid.UUID
	IsDeleted       *bool
	OnlySelected    bool
	Message         *string
	GroupID         *uuid.UUID
	ClearGroup      bool
	SetEditParams   *string
	ClearEditParams bool
	MarkProcessed   bool
}

func expandWithGroupMembers(ctx context.Context, tx *sql.Tx, ids []uuid.UUID, deletion *bool) ([]uuid.UUID, error) {
	clause, args := inClause(ids)
	selectMembers := `SELECT id FROM members`
	if deletion != nil {
		selectMembers = `SELECT g.id FROM members g JOIN media_assets m ON m.id = g.id
			WHERE m.is_deleted <> ? OR g.id IN (SELECT id FROM selected)`
		args = append(args, *deletion)
	}
	rows, err := tx.QueryContext(ctx, `
		WITH RECURSIVE selected(id) AS (SELECT id FROM media_assets WHERE id `+clause+`),
		members(id) AS (
			SELECT id FROM selected
			UNION SELECT m.id FROM media_assets m JOIN members g ON m.group_id = g.id
		) `+selectMembers, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var expanded []uuid.UUID
	for rows.Next() {
		var id uuid.UUID
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		expanded = append(expanded, id)
	}
	return expanded, rows.Err()
}

// PatchMediaAssets 分组保持单层；删除/恢复级联组成员，其余标注仅修改指定文件。
func PatchMediaAssets(patch MediaPatch) ([]model.MediaAsset, error) {
	ids := uniqueUUIDs(patch.MediaIDs)
	if len(ids) == 0 {
		return []model.MediaAsset{}, nil
	}
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()
	var assets []model.MediaAsset
	err := db.Tx(ctx, func(tx *sql.Tx) error {
		if err := ensureMediaExist(ctx, tx, ids); err != nil {
			return err
		}
		affected := ids
		var expanded []uuid.UUID
		if patch.IsDeleted != nil || patch.GroupID != nil {
			var deletion *bool
			if patch.OnlySelected && patch.GroupID == nil {
				deletion = patch.IsDeleted
			}
			var err error
			expanded, err = expandWithGroupMembers(ctx, tx, ids, deletion)
			if err != nil {
				return err
			}
			if patch.OnlySelected && len(expanded) != len(ids) {
				return ErrMediaGroupSelection
			}
			affected = uniqueUUIDs(append(append([]uuid.UUID{}, ids...), expanded...))
		}
		update := func(targets []uuid.UUID, b setBuilder) error {
			if b.isEmpty() {
				return nil
			}
			clause, args := inClause(targets)
			query, args := b.build("media_assets", "id "+clause, args...)
			_, err := tx.ExecContext(ctx, query, args...)
			return err
		}
		if patch.GroupID != nil {
			for _, id := range expanded {
				if id == *patch.GroupID {
					return ErrMediaSelfGroup
				}
			}
			var parent sql.NullString
			var deleted bool
			err := tx.QueryRowContext(ctx, `SELECT group_id, is_deleted FROM media_assets WHERE id = ?`, *patch.GroupID).Scan(&parent, &deleted)
			if errors.Is(err, sql.ErrNoRows) {
				return ErrMediaNotFound
			}
			if err != nil {
				return err
			}
			if parent.Valid || deleted {
				return ErrMediaGroupLead
			}
			var group setBuilder
			group.add("group_id = ?", *patch.GroupID)
			if err := update(expanded, group); err != nil {
				return err
			}
		} else if patch.ClearGroup {
			var group setBuilder
			group.raw("group_id = NULL")
			if err := update(ids, group); err != nil {
				return err
			}
		}
		if patch.IsDeleted != nil {
			if patch.OnlySelected && *patch.IsDeleted {
				clause, args := inClause(ids)
				var kept bool
				if err := tx.QueryRowContext(ctx, `SELECT EXISTS (
					SELECT 1 FROM duplicate_ignores WHERE media_id `+clause+`
				)`, args...).Scan(&kept); err != nil {
					return err
				}
				if kept {
					return ErrMediaKept
				}
			}
			var deletion setBuilder
			deletion.add("is_deleted = ?", *patch.IsDeleted)
			if err := update(expanded, deletion); err != nil {
				return err
			}
		}
		var b setBuilder
		if patch.Message != nil {
			var message *string
			if trimmed := strings.TrimSpace(*patch.Message); trimmed != "" {
				message = &trimmed
			}
			b.add("message = ?", message)
		}
		if patch.SetEditParams != nil {
			b.add("edit_params = ?", *patch.SetEditParams)
		} else if patch.ClearEditParams {
			b.raw("edit_params = NULL")
		}
		if patch.MarkProcessed && patch.RequestID == nil {
			b.raw("sync_count = sync_count + 1")
		}
		if patch.MarkProcessed && patch.RequestID != nil {
			fresh, err := registerProcessed(ctx, tx, *patch.RequestID, ids)
			if err != nil {
				return err
			}
			if fresh {
				clause, args := inClause(ids)
				args = append(args, *patch.RequestID)
				if _, err := tx.ExecContext(ctx, `UPDATE media_assets
					SET sync_count = sync_count + 1
					WHERE id `+clause+` AND (last_processed_request IS NULL OR last_processed_request <> ?)`, args...); err != nil {
					return err
				}
			}
		}
		if err := update(ids, b); err != nil {
			return err
		}
		clause, args := inClause(affected)
		rows, err := tx.QueryContext(ctx, `SELECT `+mediaAssetColumns("")+` FROM media_assets WHERE id `+clause, args...)
		if err != nil {
			return err
		}
		defer rows.Close()
		assets, err = scanMediaAssets(rows)
		return err
	})
	return assets, err
}

// ErrProcessedRequestMismatch 同一 request_id 被复用到不同的媒体批次时返回。
var ErrProcessedRequestMismatch = errors.New("标记已处理的请求编号已用于另一批媒体")

// registerProcessed 按 (request_id, 排序后媒体 ID 哈希) 做幂等登记；首次登记返回 true，同批次重放返回 false。
func registerProcessed(ctx context.Context, tx *sql.Tx, requestID uuid.UUID, ids []uuid.UUID) (bool, error) {
	keys := make([]string, len(ids))
	for i, id := range ids {
		keys[i] = id.String()
	}
	sort.Strings(keys)
	sum := sha256.Sum256([]byte(strings.Join(keys, ",")))
	result, err := tx.ExecContext(ctx, `INSERT OR IGNORE INTO gallery_processed_requests
		(request_id, media_ids_hash) VALUES (?, ?)`, requestID, sum[:])
	if err != nil {
		return false, err
	}
	count, err := result.RowsAffected()
	if err != nil || count > 0 {
		return count > 0, err
	}
	var previous []byte
	if err := tx.QueryRowContext(ctx, `SELECT media_ids_hash FROM gallery_processed_requests WHERE request_id = ?`, requestID).Scan(&previous); err != nil {
		return false, err
	}
	if !bytes.Equal(previous, sum[:]) {
		return false, ErrProcessedRequestMismatch
	}
	return false, nil
}
