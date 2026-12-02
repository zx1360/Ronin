package ai_repo

// 校验 SchemaReady 不缓存已取消上下文的瞬时错误，以及 ReleaseRunning 退回运行中任务并回退尝试计数。

import (
	"context"
	"errors"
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

func TestSearchNonexistentDescendantTagReturnsEmpty(t *testing.T) {
	dbFile := filepath.Join(t.TempDir(), "search_tag_test.db")
	schema := filepath.Join("..", "..", "..", "references", "db", "sqlite.sql")
	if err := db.InitGallery(config.DbConfig{File: dbFile, SchemaFile: schema}); err != nil {
		t.Fatalf("InitGallery: %v", err)
	}
	t.Cleanup(db.Close)

	mediaID := uuid.New()
	if _, err := db.Exec(context.Background(), `
		INSERT INTO media_assets (id, captured_at, file_path, hash, size_bytes)
		VALUES (?, '2026-01-01 00:00:00', '2026-01/a.jpg', X'01', 10)`, mediaID); err != nil {
		t.Fatalf("seed media: %v", err)
	}
	ids, total, err := SearchMediaIDs(context.Background(), SearchFilters{
		TagIDs:      []uuid.UUID{uuid.New()},
		Descendants: true,
		Limit:       20,
	})
	if err != nil {
		t.Fatalf("SearchMediaIDs: %v", err)
	}
	if total != 0 || len(ids) != 0 {
		t.Fatalf("不存在的标签展开后不应退化为全库结果: total=%d ids=%v", total, ids)
	}
}

func TestFinishFailedEachPreservesIndividualErrors(t *testing.T) {
	dbFile := filepath.Join(t.TempDir(), "failed_each_test.db")
	schema := filepath.Join("..", "..", "..", "references", "db", "sqlite.sql")
	if err := db.InitGallery(config.DbConfig{File: dbFile, SchemaFile: schema}); err != nil {
		t.Fatalf("InitGallery: %v", err)
	}
	t.Cleanup(db.Close)

	m1, m2 := uuid.New(), uuid.New()
	for i, id := range []uuid.UUID{m1, m2} {
		if _, err := db.Exec(context.Background(), `
			INSERT INTO media_assets (id, captured_at, file_path, hash, size_bytes)
			VALUES (?, '2026-01-01 00:00:00', ?, ?, 10)`, id, id.String()+".jpg", []byte{byte(i + 1)}); err != nil {
			t.Fatalf("seed media: %v", err)
		}
		if _, err := db.Exec(context.Background(), `
			INSERT INTO jobs (capability, media_id, status, attempts)
			VALUES ('ocr', ?, 'running', 3)`, id); err != nil {
			t.Fatalf("seed job: %v", err)
		}
	}
	var j1, j2 int64
	_ = db.Read().QueryRow(`SELECT id FROM jobs WHERE media_id = ?`, m1).Scan(&j1)
	_ = db.Read().QueryRow(`SELECT id FROM jobs WHERE media_id = ?`, m2).Scan(&j2)

	if err := FinishFailedEach(map[int64]string{j1: "错误一", j2: "错误二"}, 3, "sig"); err != nil {
		t.Fatalf("FinishFailedEach: %v", err)
	}
	var e1, e2 string
	_ = db.Read().QueryRow(`SELECT last_error FROM jobs WHERE id = ?`, j1).Scan(&e1)
	_ = db.Read().QueryRow(`SELECT last_error FROM jobs WHERE id = ?`, j2).Scan(&e2)
	if e1 != "错误一" || e2 != "错误二" {
		t.Fatalf("逐条错误信息串写: e1=%q e2=%q", e1, e2)
	}
}

func TestMergePersonsAndReassignFacesMissingTarget(t *testing.T) {
	dbFile := filepath.Join(t.TempDir(), "people_missing_test.db")
	schema := filepath.Join("..", "..", "..", "references", "db", "sqlite.sql")
	if err := db.InitGallery(config.DbConfig{File: dbFile, SchemaFile: schema}); err != nil {
		t.Fatalf("InitGallery: %v", err)
	}
	t.Cleanup(db.Close)

	missing := uuid.New()
	if _, err := MergePersons([]uuid.UUID{uuid.New()}, missing); !errors.Is(err, ErrPersonMissing) {
		t.Fatalf("MergePersons 缺少目标人物应返回 ErrPersonMissing，实得: %v", err)
	}
	if err := ReassignFaces([]uuid.UUID{uuid.New()}, &missing); !errors.Is(err, ErrPersonMissing) {
		t.Fatalf("ReassignFaces 缺少目标人物应返回 ErrPersonMissing，实得: %v", err)
	}
}
