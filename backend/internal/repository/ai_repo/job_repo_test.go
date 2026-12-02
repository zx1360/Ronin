package ai_repo

// 校验 SchemaReady 不缓存已取消上下文的瞬时错误，以及 ReleaseRunning 退回运行中任务并回退尝试计数。

import (
	"context"
	"path/filepath"
	"testing"

	"github.com/google/uuid"

	"monarch/internal/config"
	"monarch/internal/service/db"
)

func TestSchemaReadyAndReleaseRunning(t *testing.T) {
	dbFile := filepath.Join(t.TempDir(), "ai_repo_test.db")
	schema := filepath.Join("..", "..", "..", "references", "db", "sqlite.sql")
	if err := db.InitGallery(config.DbConfig{File: dbFile, SchemaFile: schema}); err != nil {
		t.Fatalf("InitGallery: %v", err)
	}
	t.Cleanup(func() { db.Close() })

	// 已取消上下文不应永久锁死 schemaReady
	canceled, cancel := context.WithCancel(context.Background())
	cancel()
	_ = SchemaReady(canceled)
	if !SchemaReady(context.Background()) {
		t.Fatal("正常上下文下 SchemaReady 应返回 true")
	}

	mediaID := uuid.New()
	if _, err := db.Exec(context.Background(), `
		INSERT INTO media_assets (id, captured_at, file_path, hash, size_bytes)
		VALUES (?, '2026-01-01 00:00:00', '2026-01/x.jpg', X'01', 10)`, mediaID); err != nil {
		t.Fatalf("seed media: %v", err)
	}
	if _, err := db.Exec(context.Background(), `
		INSERT INTO jobs (capability, media_id, status, attempts)
		VALUES ('vlm', ?, 'running', 1)`, mediaID); err != nil {
		t.Fatalf("seed job: %v", err)
	}
	var jobID int64
	if err := db.Read().QueryRow(`SELECT id FROM jobs WHERE media_id = ?`, mediaID).Scan(&jobID); err != nil {
		t.Fatalf("read job id: %v", err)
	}
	if err := ReleaseRunning([]int64{jobID}); err != nil {
		t.Fatalf("ReleaseRunning: %v", err)
	}
	var status string
	var attempts int
	if err := db.Read().QueryRow(`SELECT status, attempts FROM jobs WHERE id = ?`, jobID).Scan(&status, &attempts); err != nil {
		t.Fatalf("check job: %v", err)
	}
	if status != "pending" || attempts != 0 {
		t.Fatalf("ReleaseRunning 后 status=%q attempts=%d, want pending/0", status, attempts)
	}
}
