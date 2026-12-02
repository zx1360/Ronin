package data_repo

// 时迹（trace）单例修订备份表的乐观锁读写。

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"

	"monarch/internal/service/db"
)

// ErrTraceBackupConflict 提交的修订号已过期，需要客户端重新拉取并合并。
var ErrTraceBackupConflict = errors.New("时迹备份已更新，请重新合并")

// GetTraceBackup 读取时迹备份快照与修订号；尚无备份时返回 revision=0, snapshot=nil。
func GetTraceBackup(ctx context.Context) (int64, json.RawMessage, error) {
	var revision int64
	var raw string
	err := db.Read().QueryRowContext(ctx,
		"SELECT revision, snapshot FROM trace_backup WHERE id = 1").Scan(&revision, &raw)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, nil, nil
	}
	if err != nil {
		return 0, nil, err
	}
	return revision, json.RawMessage(raw), nil
}

// PutTraceBackup 按 baseRevision 做乐观锁写入，成功返回新修订号；版本不匹配返回 ErrTraceBackupConflict。
func PutTraceBackup(ctx context.Context, baseRevision int64, snapshot json.RawMessage) (int64, error) {
	var result sql.Result
	var err error
	if baseRevision == 0 {
		result, err = db.Exec(ctx, `INSERT INTO trace_backup (id, revision, snapshot)
			VALUES (1, 1, ?) ON CONFLICT (id) DO NOTHING`, string(snapshot))
	} else {
		result, err = db.Exec(ctx, `UPDATE trace_backup SET revision = revision + 1, snapshot = ?
			WHERE id = 1 AND revision = ?`, string(snapshot), baseRevision)
	}
	if err != nil {
		return 0, err
	}
	updated, err := result.RowsAffected()
	if err != nil {
		return 0, err
	}
	if updated == 0 {
		return 0, ErrTraceBackupConflict
	}
	return baseRevision + 1, nil
}
