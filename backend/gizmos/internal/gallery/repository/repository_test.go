package repository

import (
	"context"
	"path/filepath"
	"testing"
	"time"

	"github.com/google/uuid"

	"monarch/gizmos/internal/gallery/model"
	"monarch/internal/config"
	"monarch/internal/service/db"
)

func initTempGalleryDB(t *testing.T) {
	t.Helper()
	dbFile := filepath.Join(t.TempDir(), "gallery_test.db")
	schema := filepath.Join("..", "..", "..", "..", "references", "db", "sqlite.sql")
	if err := db.InitGallery(config.DbConfig{File: dbFile, SchemaFile: schema}); err != nil {
		t.Fatalf("InitGallery: %v", err)
	}
	t.Cleanup(func() { db.Close() })
}

func TestUpdateAssetAfterEditClearsAIAndPersons(t *testing.T) {
	initTempGalleryDB(t)
	ctx := context.Background()
	repo := NewRepository()

	id := uuid.New()
	personID := uuid.New()
	faceID := uuid.New()
	editJSON := `{"type":"image","rotation":90}`
	mime := "image/jpeg"
	thumb := "2026-01/a_thumb.jpg"
	preview := "2026-01/a_preview.jpg"
	orig := &model.MediaAsset{
		ID:          id,
		CapturedAt:  time.Now(),
		FilePath:    "2026-01/a.jpg",
		ThumbPath:   &thumb,
		PreviewPath: &preview,
		Hash:        []byte{1, 2, 3, 4},
		SizeBytes:   100,
		MimeType:    &mime,
		EditParams:  &editJSON,
	}
	if err := repo.BatchInsertMediaAssets(ctx, []*model.MediaAsset{orig}); err != nil {
		t.Fatalf("BatchInsertMediaAssets: %v", err)
	}

	// 写入全套 AI 关联数据
	for _, q := range []struct {
		sql  string
		args []any
	}{
		{`INSERT INTO media_ai (media_id, phash, caption) VALUES (?, 42, 'old')`, []any{id}},
		{`INSERT INTO media_ai_tags (media_id, tag) VALUES (?, 'sunset')`, []any{id}},
		{`INSERT INTO embeddings (media_id, kind, model, dim, scale, vec) VALUES (?, 'image', 'clip', 4, 1.0, ?)`, []any{id, []byte{1, 2, 3, 4}}},
		{`INSERT INTO persons (id, name, face_count) VALUES (?, 'Alice', 1)`, []any{personID}},
		{`INSERT INTO faces (id, media_id, person_id, bbox, det_score, quality, embedding) VALUES (?, ?, ?, '[0,0,1,1]', 0.9, 0.9, ?)`, []any{faceID, id, personID, make([]byte, 16)}},
		{`INSERT INTO jobs (capability, media_id, status) VALUES ('embed', ?, 'done')`, []any{id}},
		{`INSERT INTO deletion_candidates (media_id, reason) VALUES (?, 'blur')`, []any{id}},
	} {
		if _, err := db.Exec(ctx, q.sql, q.args...); err != nil {
			t.Fatalf("seed %s: %v", q.sql, err)
		}
	}

	edited := *orig
	edited.UpdatedAt = time.Now()
	edited.Hash = []byte{5, 6, 7, 8}
	edited.SizeBytes = 120
	if err := repo.UpdateAssetAfterEdit(ctx, &edited, orig); err != nil {
		t.Fatalf("UpdateAssetAfterEdit: %v", err)
	}

	for _, table := range []string{"media_ai", "media_ai_tags", "embeddings", "faces", "jobs", "deletion_candidates", "persons"} {
		var count int
		if err := db.Read().QueryRowContext(ctx, `SELECT COUNT(*) FROM `+table).Scan(&count); err != nil {
			t.Fatalf("count %s: %v", table, err)
		}
		if count != 0 {
			t.Fatalf("编辑后表 %s 应被清空，残留 %d 行", table, count)
		}
	}

	// 校验 HasMatchingMedia 流式早停 & GetGroupedAssetsByLeads
	empty, matched, err := repo.HasMatchingMedia(ctx, func(filePath string, hash []byte) bool {
		return filePath == "2026-01/a.jpg" && len(hash) == 4 && hash[0] == 5
	})
	if err != nil || empty || !matched {
		t.Fatalf("HasMatchingMedia = (%v, %v, %v), want (false, true, nil)", empty, matched, err)
	}

	child := &model.MediaAsset{
		ID: uuid.New(), CapturedAt: time.Now(), FilePath: "2026-01/b.jpg",
		Hash: []byte{9, 9}, SizeBytes: 10, MimeType: &mime, GroupID: &id,
	}
	if err := repo.BatchInsertMediaAssets(ctx, []*model.MediaAsset{child}); err != nil {
		t.Fatalf("insert child: %v", err)
	}
	grouped, err := repo.GetGroupedAssetsByLeads(ctx, []uuid.UUID{id})
	if err != nil || len(grouped[id]) != 1 || grouped[id][0].ID != child.ID {
		t.Fatalf("GetGroupedAssetsByLeads = %+v, err=%v", grouped, err)
	}
}
