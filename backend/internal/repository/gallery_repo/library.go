package gallery_repo

// 画廊主库唯一标识（gallery_library 单例槽位）读写，供 Torrid 校验本地工作副本绑定关系。

import (
	"context"
	"database/sql"
	"errors"

	"github.com/google/uuid"

	"monarch/internal/service/db"
)

// LibraryID 返回画廊主库 UUID；首次访问时原子生成并持久化到 slot=1。
func LibraryID(ctx context.Context) (string, error) {
	var id string
	const query = `SELECT id FROM gallery_library WHERE slot = 1`
	err := db.Read().QueryRowContext(ctx, query).Scan(&id)
	if !errors.Is(err, sql.ErrNoRows) {
		return id, err
	}
	if _, err := db.Exec(ctx, `INSERT OR IGNORE INTO gallery_library (slot, id) VALUES (1, ?)`, uuid.NewString()); err != nil {
		return "", err
	}
	err = db.Read().QueryRowContext(ctx, query).Scan(&id)
	return id, err
}
