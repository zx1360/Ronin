// Package ai_repo 提供 AI 处理层的数据访问。
// 只读写 ai 侧自有表；对 media_assets 仅做只读筛选与外键引用。
package ai_repo

import (
	"context"
	"database/sql"
	"errors"
	"math"
	"sync"

	"monarch/internal/service/db"
)

var (
	// ErrSchemaMissing 表示 AI 侧数据表尚未初始化。
	ErrSchemaMissing = errors.New("AI 数据表未初始化，请确认已执行 references/db/sqlite.sql")
	// ErrPersonMissing 表示目标人物分组不存在。
	ErrPersonMissing = errors.New("人物不存在")
)

type querier interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
	QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
	ExecContext(ctx context.Context, query string, args ...any) (sql.Result, error)
}

var (
	schemaReadyMu sync.Mutex
	schemaReadyDB *sql.DB // 仅缓存已确认就绪的当前连接池实例，不缓存瞬时错误
)

// SchemaReady 报告 AI 侧数据表是否已初始化。
func SchemaReady(ctx context.Context) bool {
	reader := db.Read()
	if reader == nil {
		return false
	}
	schemaReadyMu.Lock()
	if schemaReadyDB == reader {
		schemaReadyMu.Unlock()
		return true
	}
	schemaReadyMu.Unlock()

	var n int
	err := reader.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'jobs'`).Scan(&n)
	if err != nil || n == 0 {
		return false
	}
	schemaReadyMu.Lock()
	if db.Read() == reader {
		schemaReadyDB = reader
	}
	schemaReadyMu.Unlock()
	return true
}

func ensureSchema(ctx context.Context) error {
	if !SchemaReady(ctx) {
		return ErrSchemaMissing
	}
	return nil
}

// DecodeFloat32 把小端 BLOB 还原为 float32 切片；字节长度非 4 的倍数时返回 nil。
func DecodeFloat32(raw []byte) []float32 {
	if len(raw)%4 != 0 {
		return nil
	}
	out := make([]float32, len(raw)/4)
	for i := range out {
		bits := uint32(raw[i*4]) | uint32(raw[i*4+1])<<8 |
			uint32(raw[i*4+2])<<16 | uint32(raw[i*4+3])<<24
		out[i] = math.Float32frombits(bits)
	}
	return out
}
