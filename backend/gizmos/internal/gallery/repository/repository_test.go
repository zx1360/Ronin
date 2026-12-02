package repository

// 校验编辑写回保留已归组人脸特征、流式目录绑定探测与批量删库后的人物分组维护范围。

import (
	"context"
	"encoding/binary"
	"math"
	"path/filepath"
	"testing"
	"time"

	"github.com/google/uuid"

	"monarch/gizmos/internal/gallery/model"
	"monarch/internal/config"
	"monarch/internal/repository/ai_repo"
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

func TestUpdateAssetAfterEditPreservesPerson(t *testing.T) {
	initTempGalleryDB(t)
	ctx := context.Background()
	repo := NewRepository()

	id := uuid.New()
	personID := uuid.New()
	faceID := uuid.New()
	vector := make([]byte, 512*4)
	binary.LittleEndian.PutUint32(vector, math.Float32bits(1))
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

	for _, q := range []struct {
		sql  string
		args []any
	}{
		{`INSERT INTO media_ai (media_id, phash, caption) VALUES (?, 42, 'old')`, []any{id}},
		{`INSERT INTO media_ai_tags (media_id, tag) VALUES (?, 'sunset')`, []any{id}},
		{`INSERT INTO embeddings (media_id, kind, model, dim, scale, vec) VALUES (?, 'image', 'clip', 4, 1.0, ?)`, []any{id, []byte{1, 2, 3, 4}}},
		{`INSERT INTO persons (id, name, face_count) VALUES (?, 'Alice', 1)`, []any{personID}},
		{`INSERT INTO faces (id, media_id, person_id, bbox, det_score, quality, embedding) VALUES (?, ?, ?, '[0,0,0.2,0.2]', 0.9, 0.9, ?)`, []any{faceID, id, personID, vector}},
		{`UPDATE persons SET cover_face_id = ? WHERE id = ?`, []any{faceID, personID}},
		{`INSERT INTO faces (id, media_id, bbox, embedding) VALUES (?, ?, '[0.4,0.4,0.6,0.6]', ?)`, []any{uuid.New(), id, vector}},
		{`INSERT INTO jobs (capability, media_id, status) VALUES ('embed', ?, 'done')`, []any{id}},
		{`INSERT INTO deletion_candidates (media_id, reason) VALUES (?, 'blur')`, []any{id}},
	} {
		if _, err := db.Exec(ctx, q.sql, q.args...); err != nil {
			t.Fatalf("seed %s: %v", q.sql, err)
		}
	}
	claimFaceJob := func() int64 {
		t.Helper()
		result, err := db.Exec(ctx, `INSERT INTO jobs(capability, media_id, status) VALUES ('face', ?, 'running')`, id)
		if err != nil {
			t.Fatal(err)
		}
		jobID, err := result.LastInsertId()
		if err != nil {
			t.Fatal(err)
		}
		return jobID
	}
	oldJob := claimFaceJob()

	edited := *orig
	edited.UpdatedAt = time.Now()
	edited.Hash = []byte{5, 6, 7, 8}
	edited.SizeBytes = 120
	if err := repo.UpdateAssetAfterEdit(ctx, &edited, orig); err != nil {
		t.Fatalf("UpdateAssetAfterEdit: %v", err)
	}

	for _, table := range []string{"media_ai", "media_ai_tags", "embeddings", "jobs", "deletion_candidates"} {
		var count int
		if err := db.Read().QueryRowContext(ctx, `SELECT COUNT(*) FROM `+table).Scan(&count); err != nil {
			t.Fatalf("count %s: %v", table, err)
		}
		if count != 0 {
			t.Fatalf("编辑后表 %s 应被清空，残留 %d 行", table, count)
		}
	}
	if _, _, err := ai_repo.ReplaceFaces(oldJob, id, nil, "face-test"); err == nil {
		t.Fatal("已经失效的人脸任务写入了结果")
	}
	faces, err := ai_repo.ListFacesByMedia([]uuid.UUID{id})
	if err != nil || len(faces[id]) != 1 || faces[id][0].ID != faceID || len(faces[id][0].Box) != 0 {
		t.Fatalf("编辑后人脸特征应保留并等待重检: %v, %v", faces, err)
	}
	newJob := claimFaceJob()
	added, _, err := ai_repo.ReplaceFaces(newJob, id, []ai_repo.FaceWrite{{
		ID: uuid.New(), MediaID: id, Box: []float32{0.7, 0.1, 0.9, 0.3}, Embedding: vector,
	}}, "face-test")
	if err != nil || len(added) != 0 {
		t.Fatalf("重检应复用原人脸: %v, %v", added, err)
	}
	faces, err = ai_repo.ListFacesByMedia([]uuid.UUID{id})
	if err != nil || len(faces[id]) != 1 || faces[id][0].ID != faceID ||
		len(faces[id][0].Box) != 4 || faces[id][0].Box[0] < 0.6 ||
		faces[id][0].PersonID == nil || *faces[id][0].PersonID != personID.String() {
		t.Fatalf("重检后人脸框或归属错误: %v, %v", faces, err)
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

func TestBatchDeleteAssetRecordsRefreshesOnlyLinkedPersons(t *testing.T) {
	initTempGalleryDB(t)
	ctx := t.Context()
	repo := NewRepository()
	asset := &model.MediaAsset{ID: uuid.New(), CapturedAt: time.Now(), FilePath: "a.jpg", Hash: []byte{1}, IsDeleted: true}
	if err := repo.BatchInsertMediaAssets(ctx, []*model.MediaAsset{asset}); err != nil {
		t.Fatal(err)
	}
	named, unnamed, unrelated := uuid.New(), uuid.New(), uuid.New()
	for _, q := range []struct {
		sql  string
		args []any
	}{
		{`INSERT INTO persons(id, name, face_count) VALUES (?, 'Alice', 1), (?, NULL, 1), (?, NULL, 4)`, []any{named, unnamed, unrelated}},
		{`INSERT INTO faces(id, media_id, person_id, bbox, embedding) VALUES
			(?, ?, ?, '[0,0,1,1]', X'00'), (?, ?, ?, '[0,0,1,1]', X'00')`, []any{uuid.New(), asset.ID, named, uuid.New(), asset.ID, unnamed}},
		{`UPDATE persons SET cover_face_id = (SELECT id FROM faces WHERE person_id = persons.id) WHERE id IN (?, ?)`, []any{named, unnamed}},
	} {
		if _, err := db.Exec(ctx, q.sql, q.args...); err != nil {
			t.Fatal(err)
		}
	}
	if err := repo.BatchDeleteAssetRecords(ctx, []*model.MediaAsset{asset}); err != nil {
		t.Fatal(err)
	}
	persons, err := ai_repo.ListPersons()
	if err != nil || len(persons) != 2 {
		t.Fatalf("删除后应保留命名和无关人物: %+v, %v", persons, err)
	}
	if persons[0].ID != unrelated || persons[0].FaceCount != 4 || persons[1].ID != named ||
		persons[1].FaceCount != 0 || persons[1].CoverFaceID != nil || persons[1].Name == nil || *persons[1].Name != "Alice" {
		t.Fatalf("人物维护范围或统计错误: %+v", persons)
	}
}
