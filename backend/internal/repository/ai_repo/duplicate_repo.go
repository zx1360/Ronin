package ai_repo

// 去重人工判定（duplicate_ignores）读写：被标记为"非重复"的媒体不再参与近重复分组与清理推荐。

import (
	"database/sql"
	"strings"

	"github.com/google/uuid"

	"monarch/internal/dbutil"
	"monarch/internal/service/db"
)

// ListDuplicateIgnoreIDs 返回全部被标记为"非重复"的媒体 ID（按标记时间倒序）。
func ListDuplicateIgnoreIDs() ([]uuid.UUID, error) {
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	rows, err := db.Read().QueryContext(ctx,
		`SELECT media_id FROM duplicate_ignores ORDER BY created_at DESC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var ids []uuid.UUID
	for rows.Next() {
		var id uuid.UUID
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		ids = append(ids, id)
	}
	return ids, rows.Err()
}

// LoadDuplicateIgnores 返回被忽略媒体的集合（分组计算用）。
func LoadDuplicateIgnores() (map[uuid.UUID]struct{}, error) {
	ids, err := ListDuplicateIgnoreIDs()
	if err != nil {
		return nil, err
	}
	set := make(map[uuid.UUID]struct{}, len(ids))
	for _, id := range ids {
		set[id] = struct{}{}
	}
	return set, nil
}

// IgnoreDuplicates 追加"非重复"标记（幂等），返回实际新增条数。
func IgnoreDuplicates(ids []uuid.UUID) (int64, error) {
	if len(ids) == 0 {
		return 0, nil
	}
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	var total int64
	err := db.Tx(ctx, func(tx *sql.Tx) error {
		for start := 0; start < len(ids); start += insertChunk {
			chunk := ids[start:min(start+insertChunk, len(ids))]
			values := make([]string, len(chunk))
			for i := range values {
				values[i] = "(?)"
			}
			res, err := tx.ExecContext(ctx,
				`INSERT INTO duplicate_ignores (media_id) VALUES `+strings.Join(values, ", ")+
					` ON CONFLICT (media_id) DO NOTHING`, dbutil.Args(chunk)...)
			if err != nil {
				return err
			}
			n, _ := res.RowsAffected()
			total += n
		}
		return nil
	})
	return total, err
}

// UnignoreDuplicates 取消"非重复"标记，返回恢复条数。
func UnignoreDuplicates(ids []uuid.UUID) (int64, error) {
	if len(ids) == 0 {
		return 0, nil
	}
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	var total int64
	err := db.Tx(ctx, func(tx *sql.Tx) error {
		for start := 0; start < len(ids); start += insertChunk {
			chunk := ids[start:min(start+insertChunk, len(ids))]
			res, err := tx.ExecContext(ctx,
				`DELETE FROM duplicate_ignores WHERE media_id IN (`+dbutil.Placeholders(len(chunk))+`)`,
				dbutil.Args(chunk)...)
			if err != nil {
				return err
			}
			n, _ := res.RowsAffected()
			total += n
		}
		return nil
	})
	return total, err
}
