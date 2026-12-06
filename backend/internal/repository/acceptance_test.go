// Package repository_test 验证 Monarch 数据访问与同步契约。
package repository_test

// 数据层验收测试，覆盖 AI 产物/任务/检索、画廊标签与媒体变更、用户数据同步与漫画查询；
// 默认使用临时种子库，设置 MONARCH_DB_SRC 时可复制只读源库做快照兼容性验收。

import (
	"context"
	"database/sql"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"monarch/internal/dbutil"
	"monarch/internal/model"
	"monarch/internal/repository/ai_repo"
	"monarch/internal/repository/comic_repo"
	"monarch/internal/repository/data_repo"
	"monarch/internal/repository/gallery_repo"
	"monarch/internal/service/db"
	"monarch/internal/testdb"
)

func TestMain(m *testing.M) {
	os.Exit(runAcceptance(m))
}

func runAcceptance(m *testing.M) int {
	dir, err := os.MkdirTemp("", "monarch-acceptance")
	if err != nil {
		fmt.Fprintf(os.Stderr, "创建临时目录失败: %v\n", err)
		return 1
	}
	defer os.RemoveAll(dir)
	dst := filepath.Join(dir, "monarch_test.db")
	src := os.Getenv("MONARCH_DB_SRC")
	if src != "" {
		if err := copyDatabase(src, dst); err != nil {
			fmt.Fprintf(os.Stderr, "复制数据库失败: %v\n", err)
			return 1
		}
	}
	if err := db.Init(testdb.Config(dst)); err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	defer db.Close()
	if src == "" {
		if err := seedAcceptance(); err != nil {
			fmt.Fprintf(os.Stderr, "创建测试数据失败: %v\n", err)
			return 1
		}
	}
	return m.Run()
}

func seedAcceptance() error {
	return db.Tx(context.Background(), func(tx *sql.Tx) error {
		for i := 1; i <= 32; i++ {
			id := fmt.Sprintf("00000000-0000-4000-8000-%012d", i)
			if _, err := tx.Exec(`INSERT INTO media_assets(id, captured_at, file_path, hash, mime_type)
				VALUES (?, ?, ?, ?, 'image/jpeg')`, id,
				fmt.Sprintf("2024-06-%02d 12:00:00.000", (i-1)%28+1),
				fmt.Sprintf("test/%d.jpg", i), []byte(id)); err != nil {
				return err
			}
		}
		_, err := tx.Exec(`
			INSERT INTO essay_labels(id, name) VALUES ('11111111-1111-4111-8111-111111111111', '测试');
			INSERT INTO essay_articles(id, date, content, imgs, labels, messages)
			VALUES ('22222222-2222-4222-8222-222222222222', '2024-06-01 12:00:00.000', '测试随笔',
			 '["img_storage/essay/test.jpg"]', '["11111111-1111-4111-8111-111111111111"]', '[{"content":"测试"}]');
			INSERT INTO essay_year_summaries(year, essay_count, word_count, month_summaries) VALUES (2024, 1, 4, '[]');
			INSERT INTO booklet_styles(id, start_date, tasks)
			VALUES ('33333333-3333-4333-8333-333333333333', '2024-06-01 00:00:00.000', '[{"image":"img_storage/booklet/test.jpg"}]');
			INSERT INTO booklet_records(id, style_id, date, task_completion)
			VALUES ('44444444-4444-4444-8444-444444444444', '33333333-3333-4333-8333-333333333333', '2024-06-01', '{}');
			INSERT INTO comic_sites(id, code, name) VALUES (1, 'test', '测试站');
			INSERT INTO comics(id, title, site_id, site_comic_id, detail_url) VALUES (1, '测试漫画', 1, '1', 'https://example.invalid/1');
			INSERT INTO comic_chapters(id, comic_id, site_id, chapter_no, title, url, rel_dir)
			VALUES (1, 1, 1, 1, '第一章', 'https://example.invalid/chapter/1', 'test/001');
			INSERT INTO comic_images(chapter_id, sort_num, file_name, width, height) VALUES (1, 1, '1.jpg', 100, 200);
		`)
		return err
	})
}

func copyDatabase(src, dst string) error {
	abs, err := filepath.Abs(src)
	if err != nil {
		return err
	}
	source, err := sql.Open("sqlite", "file:"+filepath.ToSlash(abs)+"?mode=ro&_pragma=busy_timeout(10000)")
	if err != nil {
		return err
	}
	defer source.Close()
	// 包含 WAL 中已提交的数据；源连接只读，测试只修改目标副本。
	_, err = source.Exec("VACUUM INTO ?", dst)
	return err
}

func clearTestVLMJobs(t *testing.T) {
	t.Helper()
	if _, err := db.Exec(t.Context(), "DELETE FROM jobs WHERE capability = ?", model.CapVLM); err != nil {
		t.Fatal(err)
	}
}

// sampleMediaID 取一个未删除的媒体 ID。
func sampleMediaID(t *testing.T) uuid.UUID {
	t.Helper()
	var raw string
	err := db.Read().QueryRow(
		`SELECT id FROM media_assets WHERE is_deleted = 0 ORDER BY captured_at DESC LIMIT 1`).Scan(&raw)
	if err != nil {
		t.Fatalf("取样本媒体失败: %v", err)
	}
	id, err := uuid.Parse(raw)
	if err != nil {
		t.Fatalf("媒体 ID 非法: %v", err)
	}
	return id
}

// AI 产物写入

func TestAiWrites(t *testing.T) {
	mediaID := sampleMediaID(t)

	if err := ai_repo.SavePHash(mediaID, -1, "preview256|go-dct-phash"); err != nil {
		t.Fatalf("写入感知哈希失败: %v", err)
	}
	if err := ai_repo.SaveOCR(mediaID, "验收用 OCR 文本", "ai1024|rapidocr-ppocr"); err != nil {
		t.Fatalf("写入 OCR 失败: %v", err)
	}
	if err := ai_repo.SaveVLM(mediaID, "验收用描述", []string{"标签A", "标签B", "标签A", ""}, "ai1024|ollama:test"); err != nil {
		t.Fatalf("写入 VLM 失败: %v", err)
	}

	detail, err := ai_repo.GetMediaDetail(mediaID)
	if err != nil {
		t.Fatalf("读取媒体 AI 详情失败: %v", err)
	}
	if detail.PHash == nil || *detail.PHash != -1 {
		t.Fatalf("感知哈希不符: %v", detail.PHash)
	}
	if detail.Caption == nil || *detail.Caption != "验收用描述" {
		t.Fatalf("描述不符: %v", detail.Caption)
	}
	if len(detail.VLMTags) != 2 {
		t.Fatalf("AI 标签应去空去重后为 2 条，实际 %v", detail.VLMTags)
	}

	vec := make([]byte, 8)
	for i := range vec {
		vec[i] = byte(i + 1)
	}
	if err := ai_repo.SaveEmbeddings([]ai_repo.EmbeddingWrite{{
		MediaID: mediaID, Kind: "image", Model: "test-model", Dim: 8, Scale: 0.5, Vec: vec,
	}}); err != nil {
		t.Fatalf("写入向量失败: %v", err)
	}
	row, err := ai_repo.GetEmbedding(mediaID, "image", "test-model")
	if err != nil || row == nil {
		t.Fatalf("读取向量失败: %v row=%v", err, row)
	}
	if row.Dim != 8 || len(row.Vec) != 8 || row.Vec[0] != 1 {
		t.Fatalf("向量内容不符: %+v", row)
	}
	if n, err := ai_repo.EmbeddingCount(t.Context(), "image", "test-model"); err != nil || n != 1 {
		t.Fatalf("向量计数不符: n=%d err=%v", n, err)
	}

	// 人脸写入（bbox 走 JSON 文本）
	var faceJobID int64
	if err := db.Tx(t.Context(), func(tx *sql.Tx) error {
		return tx.QueryRowContext(t.Context(), `INSERT INTO jobs (media_id, capability, status) VALUES (?, 'face', 'running')
			ON CONFLICT(capability, media_id) DO UPDATE SET status = 'running' RETURNING id`, mediaID).Scan(&faceJobID)
	}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _, _ = db.Exec(context.Background(), `DELETE FROM jobs WHERE id = ?`, faceJobID) })
	if _, _, err := ai_repo.ReplaceFaces(faceJobID, mediaID, []ai_repo.FaceWrite{{
		ID: uuid.New(), MediaID: mediaID, Box: []float32{0.1, 0.2, 0.3, 0.4},
		DetScore: 0.9, Quality: 0.8, Embedding: make([]byte, 2048),
	}}, "ai1024|insightface-buffalo_l"); err != nil {
		t.Fatalf("写入人脸失败: %v", err)
	}
	faces, err := ai_repo.ListFacesByMedia([]uuid.UUID{mediaID})
	if err != nil {
		t.Fatalf("读取人脸失败: %v", err)
	}
	if len(faces[mediaID]) != 1 {
		t.Fatalf("人脸数不符: %v", faces[mediaID])
	}
	box := faces[mediaID][0].Box
	if len(box) != 4 || box[0] < 0.09 || box[0] > 0.11 {
		t.Fatalf("bbox 往返不符: %v", box)
	}

	personID, otherID := uuid.New(), uuid.New()
	faceID := faces[mediaID][0].ID
	if err := ai_repo.ApplyFaceGroups(t.Context(), []ai_repo.FaceGroup{
		{PersonID: personID, FaceIDs: []uuid.UUID{faceID}, New: true},
		{PersonID: otherID, New: true},
	}, false); err != nil {
		t.Fatalf("创建人物并分配人脸失败: %v", err)
	}
	persons, err := ai_repo.ListPersons()
	if err != nil {
		t.Fatalf("读取人物失败: %v", err)
	}
	var found *model.AiPerson
	for i := range persons {
		if persons[i].ID == personID {
			found = &persons[i]
		}
	}
	if found == nil || found.FaceCount != 1 || found.CoverFaceID == nil {
		t.Fatalf("人物统计不符: %+v", found)
	}
	if _, err := ai_repo.MergePersons([]uuid.UUID{otherID}, personID); err != nil {
		t.Fatalf("合并人物失败: %v", err)
	}
	name := "验收人物"
	if err := ai_repo.RenamePerson(personID, &name); err != nil {
		t.Fatalf("重命名人物失败: %v", err)
	}
	if err := ai_repo.DeletePerson(personID); err != nil {
		t.Fatalf("删除人物失败: %v", err)
	}
	if err := ai_repo.DeletePerson(personID); err != ai_repo.ErrPersonMissing {
		t.Fatalf("重复删除应返回 ErrPersonMissing，实际 %v", err)
	}
	if err := ai_repo.ApplyFaceGroups(t.Context(), []ai_repo.FaceGroup{
		{PersonID: personID, FaceIDs: []uuid.UUID{faceID}, New: true},
	}, false); err != nil {
		t.Fatalf("准备重置前的人物失败: %v", err)
	}
	if err := ai_repo.ApplyFaceGroups(t.Context(), nil, true); err != nil {
		t.Fatalf("重置人脸归属失败: %v", err)
	}
	faces, err = ai_repo.ListFacesByMedia([]uuid.UUID{mediaID})
	if err != nil || len(faces[mediaID]) != 1 || faces[mediaID][0].PersonID != nil {
		t.Fatalf("重置应保留人脸并解除归属: %v, %v", faces, err)
	}

	// 去重人工判定
	if n, err := ai_repo.IgnoreDuplicates([]uuid.UUID{mediaID}); err != nil || n != 1 {
		t.Fatalf("标记非重复失败: n=%d err=%v", n, err)
	}
	if n, err := ai_repo.IgnoreDuplicates([]uuid.UUID{mediaID}); err != nil || n != 0 {
		t.Fatalf("重复标记应幂等: n=%d err=%v", n, err)
	}
	if ignores, err := ai_repo.LoadDuplicateIgnores(); err != nil || len(ignores) != 1 {
		t.Fatalf("读取忽略集合失败: n=%d err=%v", len(ignores), err)
	}
	if n, err := ai_repo.UnignoreDuplicates([]uuid.UUID{mediaID}); err != nil || n != 1 {
		t.Fatalf("取消标记失败: n=%d err=%v", n, err)
	}
}

// AI 任务队列

func TestAiJobQueue(t *testing.T) {
	clearTestVLMJobs(t)
	var mediaIDs []uuid.UUID
	rows, err := db.Read().Query(
		`SELECT id FROM media_assets WHERE is_deleted = 0 ORDER BY captured_at DESC LIMIT 300`)
	if err != nil {
		t.Fatalf("取样本媒体失败: %v", err)
	}
	for rows.Next() {
		var raw string
		if err := rows.Scan(&raw); err != nil {
			rows.Close()
			t.Fatalf("扫描媒体失败: %v", err)
		}
		id, _ := uuid.Parse(raw)
		mediaIDs = append(mediaIDs, id)
	}
	rows.Close()
	if len(mediaIDs) == 0 {
		t.Skip("跳过：库中没有媒体")
	}

	// 入队（幂等）→ 认领 → 完成/失败/退回/重试
	if n, err := ai_repo.Enqueue(model.CapVLM, mediaIDs, "ai1024|ollama:test"); err != nil || n != int64(len(mediaIDs)) {
		t.Fatalf("入队失败: n=%d err=%v", n, err)
	}
	if n, err := ai_repo.Enqueue(model.CapVLM, mediaIDs, "ai1024|ollama:test"); err != nil || n != 0 {
		t.Fatalf("重复入队应幂等: n=%d err=%v", n, err)
	}
	pending, err := ai_repo.PendingCapabilities(context.Background())
	if err != nil || !slices.Contains(pending, model.CapVLM) {
		t.Fatalf("入队后应有待处理任务: pending=%v err=%v", pending, err)
	}

	claimed, err := ai_repo.Claim(model.CapVLM, 16)
	if err != nil {
		t.Fatalf("认领任务失败: %v", err)
	}
	if len(claimed) != 16 {
		t.Fatalf("应认领 16 条，实际 %d", len(claimed))
	}
	if err := ai_repo.FinishDone([]int64{claimed[0].JobID}, "ai1024|ollama:test"); err != nil {
		t.Fatalf("标记完成失败: %v", err)
	}
	if err := ai_repo.FinishFailed([]int64{claimed[1].JobID}, "验收失败原因", 1,
		"ai1024|ollama:test"); err != nil {
		t.Fatalf("标记失败失败: %v", err)
	}
	if err := ai_repo.ReleaseRunning([]int64{claimed[2].JobID}); err != nil {
		t.Fatalf("退回任务失败: %v", err)
	}
	if _, err := ai_repo.RecoverStaleRunning(0, 3); err != nil {
		t.Fatalf("回收孤儿任务失败: %v", err)
	}
	if n, err := ai_repo.RetryFailed(model.CapVLM, nil); err != nil || n < 1 {
		t.Fatalf("重试失败任务失败: n=%d err=%v", n, err)
	}

	jobs, total, err := ai_repo.ListJobs(model.CapVLM, "", 5, 0)
	if err != nil || len(jobs) != 5 || total < len(mediaIDs) {
		t.Fatalf("任务列表不符: n=%d total=%d err=%v", len(jobs), total, err)
	}
	if jobs[0].CreatedAt.Time().IsZero() {
		t.Fatalf("任务时间字段未解析: %+v", jobs[0])
	}

	stats, err := ai_repo.Stats()
	if err != nil || len(stats) != len(model.AllCapabilities) {
		t.Fatalf("队列统计不符: n=%d err=%v", len(stats), err)
	}
}

// TestAiStaleInput 校验指纹差异统计与显式重生成。
func TestAiStaleInput(t *testing.T) {
	clearTestVLMJobs(t)
	mediaIDs := []uuid.UUID{sampleMediaID(t)}
	const current = "ai1024|ollama:current"

	if _, err := ai_repo.RegenerateMedia(model.CapVLM, mediaIDs, current); err != nil {
		t.Fatalf("入队失败: %v", err)
	}
	claimed, err := ai_repo.Claim(model.CapVLM, 1)
	if err != nil || len(claimed) != 1 {
		t.Fatalf("认领失败: n=%d err=%v", len(claimed), err)
	}
	// 失败任务（attempts 已到上限）应带上当前指纹
	if err := ai_repo.FinishFailed([]int64{claimed[0].JobID}, "验收失败", 1, current); err != nil {
		t.Fatalf("标记失败失败: %v", err)
	}
	if n, err := ai_repo.CountStaleInput(model.CapVLM, current); err != nil || n != 0 {
		t.Fatalf("失败任务不应被判为待重排: n=%d err=%v", n, err)
	}
	// 换成另一个执行者后，同一条已完成/已失败的任务应被判为待重排
	if n, err := ai_repo.CountStaleInput(model.CapVLM, "ai1024|ollama:other"); err != nil || n != 1 {
		t.Fatalf("指纹变更应被判为待重排: n=%d err=%v", n, err)
	}
	if n, err := ai_repo.RegenerateMedia(model.CapVLM, mediaIDs, "ai1024|ollama:other"); err != nil || n != 1 {
		t.Fatalf("显式重生成失败: n=%d err=%v", n, err)
	}
	if n, err := ai_repo.CountStaleInput(model.CapVLM, "ai1024|ollama:other"); err != nil || n != 0 {
		t.Fatalf("重排后不应再判为待重排: n=%d err=%v", n, err)
	}
}

// AI 检索

func TestAiSearch(t *testing.T) {
	if _, err := db.Exec(t.Context(), "DELETE FROM media_ai_tags"); err != nil {
		t.Fatal(err)
	}
	mediaID := sampleMediaID(t)
	if err := ai_repo.SaveOCR(mediaID, "独一无二的验收检索词", "ai1024|rapidocr-ppocr"); err != nil {
		t.Fatalf("写入 OCR 失败: %v", err)
	}
	if err := ai_repo.SaveVLM(mediaID, "", []string{"验收专属标签"}, "ai1024|ollama:test"); err != nil {
		t.Fatalf("写入 VLM 失败: %v", err)
	}

	ids, total, err := ai_repo.SearchMediaIDs(t.Context(), ai_repo.SearchFilters{
		Keyword: "独一无二的验收检索词", Limit: 10,
	})
	if err != nil {
		t.Fatalf("关键词检索失败: %v", err)
	}
	if total != 1 || len(ids) != 1 || ids[0] != mediaID {
		t.Fatalf("关键词检索结果不符: total=%d ids=%v", total, ids)
	}

	if _, total, err := ai_repo.SearchMediaIDs(t.Context(), ai_repo.SearchFilters{
		VLMTags: []string{"验收专属标签"}, Limit: 10,
	}); err != nil || total != 1 {
		t.Fatalf("AI 标签筛选不符: total=%d err=%v", total, err)
	}

	tags, err := ai_repo.ListVLMTags(t.Context(), 100)
	if err != nil {
		t.Fatalf("AI 标签聚合失败: %v", err)
	}
	found := false
	for _, tag := range tags {
		if tag.Tag == "验收专属标签" && tag.Count == 1 {
			found = true
		}
	}
	if !found {
		t.Fatalf("AI 标签聚合缺少验收标签: %v", tags)
	}

	if _, err := ai_repo.CountMediaMissingAll(); err != nil {
		t.Fatalf("待处理统计失败: %v", err)
	}
	if !ai_repo.SchemaReady(context.Background()) {
		t.Fatal("SchemaReady 应为 true")
	}
}

// 标签树与媒体标注

func TestGalleryTagTree(t *testing.T) {
	root, err := gallery_repo.CreateTag("验收根", nil)
	if err != nil {
		t.Fatalf("创建根标签失败: %v", err)
	}
	if root.FullPath != "验收根" {
		t.Fatalf("根标签路径不符: %q", root.FullPath)
	}
	child, err := gallery_repo.CreateTag("验收子", &root.ID)
	if err != nil {
		t.Fatalf("创建子标签失败: %v", err)
	}
	if child.FullPath != "验收根/验收子" {
		t.Fatalf("子标签路径不符: %q", child.FullPath)
	}
	if _, err := gallery_repo.CreateTag("验收子", &root.ID); err != gallery_repo.ErrTagNameConflict {
		t.Fatalf("同级同名应冲突，实际 %v", err)
	}
	missing := uuid.New()
	if _, err := gallery_repo.CreateTag("x", &missing); err != gallery_repo.ErrTagParentNotFound {
		t.Fatalf("父标签不存在应报错，实际 %v", err)
	}

	// 改名 → 子路径级联
	newName := "验收根改"
	if _, err := gallery_repo.UpdateTag(root.ID, gallery_repo.TagPatch{Name: &newName}); err != nil {
		t.Fatalf("改名失败: %v", err)
	}
	got, err := gallery_repo.FetchTagByID(child.ID)
	if err != nil || got.FullPath != "验收根改/验收子" {
		t.Fatalf("改名后子路径未级联: %+v err=%v", got, err)
	}

	// 环检测：把父挂到子下
	if _, err := gallery_repo.UpdateTag(root.ID, gallery_repo.TagPatch{ParentID: &child.ID}); err != gallery_repo.ErrTagCycle {
		t.Fatalf("环检测失败，实际 %v", err)
	}

	// 移动到根级
	if _, err := gallery_repo.UpdateTag(child.ID, gallery_repo.TagPatch{MoveToRoot: true}); err != nil {
		t.Fatalf("移动到根级失败: %v", err)
	}
	got, _ = gallery_repo.FetchTagByID(child.ID)
	if got.FullPath != "验收子" {
		t.Fatalf("移动后路径不符: %q", got.FullPath)
	}

	// 子孙展开（自身 + 全部子孙）
	grand, err := gallery_repo.CreateTag("验收孙", &root.ID)
	if err != nil {
		t.Fatalf("创建孙标签失败: %v", err)
	}
	expanded, err := gallery_repo.ExpandTagIDs([]uuid.UUID{root.ID})
	if err != nil || len(expanded) != 2 {
		t.Fatalf("标签展开不符: %v err=%v", expanded, err)
	}

	// 媒体打标签 + 含子孙筛选
	mediaID := sampleMediaID(t)
	if _, err := gallery_repo.ReplaceMediaTags(mediaID, []uuid.UUID{grand.ID}); err != nil {
		t.Fatalf("全量替换标签失败: %v", err)
	}
	_, _, total, err := gallery_repo.FetchMediaAssetsByQuery(t.Context(), model.MediaQueryParams{
		TagIDs: root.ID.String(), IncludeDescendants: true, Limit: 10,
	})
	if err != nil || total != 1 {
		t.Fatalf("含子孙标签筛选不符: total=%d err=%v", total, err)
	}
	// 移除 grand、加上 child：受影响行数 = 1 删 + 1 增
	if affected, err := gallery_repo.AddRemoveMediaTags(
		[]uuid.UUID{mediaID}, []uuid.UUID{child.ID}, []uuid.UUID{grand.ID}); err != nil || affected != 2 {
		t.Fatalf("批量增删标签不符: affected=%d err=%v", affected, err)
	}
	links, err := gallery_repo.FetchMediaTagLinks([]uuid.UUID{mediaID})
	if err != nil || len(links) != 1 || links[0].TagID != child.ID {
		t.Fatalf("批量增删后的标签集合不符: %v err=%v", links, err)
	}

	// 删除父标签应级联删除孙标签
	deleted, err := gallery_repo.DeleteTag(root.ID)
	if err != nil || len(deleted) != 2 {
		t.Fatalf("级联删除标签不符: %v err=%v", deleted, err)
	}
	if _, err := gallery_repo.DeleteTag(root.ID); err != gallery_repo.ErrTagNotFound {
		t.Fatalf("重复删除应为 ErrTagNotFound，实际 %v", err)
	}
	if _, err := gallery_repo.DeleteTag(child.ID); err != nil {
		t.Fatalf("清理根级子标签失败: %v", err)
	}
}

func TestGalleryMediaPatch(t *testing.T) {
	mediaID := sampleMediaID(t)

	message := "验收备注"
	patched, err := gallery_repo.PatchMediaAssets(gallery_repo.MediaPatch{
		MediaIDs: []uuid.UUID{mediaID}, Message: &message, MarkProcessed: true,
	})
	if err != nil || len(patched) != 1 {
		t.Fatalf("更新媒体标注失败: %v", err)
	}
	if patched[0].Message != message {
		t.Fatalf("备注未写入: %q", patched[0].Message)
	}
	if patched[0].SyncCount < 1 {
		t.Fatalf("sync_count 未自增: %d", patched[0].SyncCount)
	}

	edit := `{"type":"image","rotation":90}`
	if _, err := gallery_repo.PatchMediaAssets(gallery_repo.MediaPatch{
		MediaIDs: []uuid.UUID{mediaID}, SetEditParams: &edit,
	}); err != nil {
		t.Fatalf("写入编辑参数失败: %v", err)
	}
	got, _ := gallery_repo.FetchMediaAssetByID(mediaID)
	if got.EditParams == nil || *got.EditParams != edit {
		t.Fatalf("编辑参数未写入: %v", got.EditParams)
	}
	if _, err := gallery_repo.PatchMediaAssets(gallery_repo.MediaPatch{
		MediaIDs: []uuid.UUID{mediaID}, ClearEditParams: true,
	}); err != nil {
		t.Fatalf("清除编辑参数失败: %v", err)
	}

	// 自捆绑应被拒绝
	if _, err := gallery_repo.PatchMediaAssets(gallery_repo.MediaPatch{
		MediaIDs: []uuid.UUID{mediaID}, GroupID: &mediaID,
	}); err != gallery_repo.ErrMediaSelfGroup {
		t.Fatalf("自捆绑应报错，实际 %v", err)
	}

	// 软删除 + 恢复（此处只改状态，不动磁盘）
	yes := true
	if _, err := gallery_repo.PatchMediaAssets(gallery_repo.MediaPatch{
		MediaIDs: []uuid.UUID{mediaID}, IsDeleted: &yes,
	}); err != nil {
		t.Fatalf("软删除失败: %v", err)
	}
	_, _, onlyDeleted, err := gallery_repo.FetchMediaAssetsByQuery(t.Context(), model.MediaQueryParams{
		OnlyDeleted: true, Limit: 1000,
	})
	if err != nil || onlyDeleted < 1 {
		t.Fatalf("仅已删除筛选不符: %d err=%v", onlyDeleted, err)
	}
	no := false
	if _, err := gallery_repo.PatchMediaAssets(gallery_repo.MediaPatch{
		MediaIDs: []uuid.UUID{mediaID}, IsDeleted: &no,
	}); err != nil {
		t.Fatalf("恢复失败: %v", err)
	}

	// 不存在的媒体
	if _, err := gallery_repo.PatchMediaAssets(gallery_repo.MediaPatch{
		MediaIDs: []uuid.UUID{uuid.New()}, Message: &message,
	}); err != gallery_repo.ErrMediaNotFound {
		t.Fatalf("不存在媒体应报错，实际 %v", err)
	}

	if _, err := gallery_repo.FetchGalleryOverview(); err != nil {
		t.Fatalf("总览统计失败: %v", err)
	}
	if _, err := gallery_repo.FetchMediaAssetsWithParams(model.BatchQueryParams{Limit: 5}); err != nil {
		t.Fatalf("batch 查询失败: %v", err)
	}
	if _, err := gallery_repo.FetchAllTags(); err != nil {
		t.Fatalf("标签列表失败: %v", err)
	}
}

// 用户数据同步合并

func TestUserDataReplace(t *testing.T) {
	articles, err := data_repo.FetchAllEssayArticles()
	if err != nil {
		t.Fatalf("读取随笔失败: %v", err)
	}
	labels, err := data_repo.FetchAllEssayLabels()
	if err != nil {
		t.Fatalf("读取标签失败: %v", err)
	}
	summaries, err := data_repo.FetchAllEssayYearSummaries()
	if err != nil {
		t.Fatalf("读取年度汇总失败: %v", err)
	}
	_ = summaries
	if err := data_repo.MergeSync("essay", data_repo.SyncData{
		SyncVersion: data_repo.SyncVersion, Essays: articles, Labels: labels,
	}); err != nil {
		t.Fatalf("合并随笔失败: %v", err)
	}
	again, err := data_repo.FetchAllEssayArticles()
	if err != nil || len(again) != len(articles) {
		t.Fatalf("回写后行数不符: %d → %d err=%v", len(articles), len(again), err)
	}
	for i := range again {
		if len(again[i].Imgs) != len(articles[i].Imgs) || len(again[i].Labels) != len(articles[i].Labels) {
			t.Fatalf("第 %d 条随笔的 JSON 数组字段丢失", i)
		}
		if string(again[i].Messages) != string(articles[i].Messages) {
			t.Fatalf("第 %d 条随笔的 messages 不一致", i)
		}
	}

	styles, err := data_repo.FetchAllBookletStyles()
	if err != nil {
		t.Fatalf("读取打卡样式失败: %v", err)
	}
	records, err := data_repo.FetchAllBookletRecords()
	if err != nil {
		t.Fatalf("读取打卡记录失败: %v", err)
	}
	if err := data_repo.MergeSync("booklet", data_repo.SyncData{
		SyncVersion: data_repo.SyncVersion, Styles: styles, Records: records,
	}); err != nil {
		t.Fatalf("合并打卡数据失败: %v", err)
	}
	stylesAgain, _ := data_repo.FetchAllBookletStyles()
	recordsAgain, _ := data_repo.FetchAllBookletRecords()
	if len(stylesAgain) != len(styles) || len(recordsAgain) != len(records) {
		t.Fatalf("打卡数据回写后行数不符: %d/%d → %d/%d",
			len(styles), len(records), len(stylesAgain), len(recordsAgain))
	}
	for i := range recordsAgain {
		if recordsAgain[i].Date.Time().Format("2006-01-02") != records[i].Date.Time().Format("2006-01-02") {
			t.Fatalf("打卡记录 date 往返不一致: %v → %v", records[i].Date, recordsAgain[i].Date)
		}
	}

	if refs, err := data_repo.CollectEssayReferencedImages(); err != nil {
		t.Fatalf("收集随笔图片引用失败: %v", err)
	} else if len(refs) == 0 {
		t.Fatal("随笔图片引用不应为空")
	}
	if refs, err := data_repo.CollectBookletReferencedImages(); err != nil {
		t.Fatalf("收集打卡图片引用失败: %v", err)
	} else if len(refs) == 0 {
		t.Fatal("打卡图片引用不应为空")
	}
}

// comix 漫画读取与管理字段

func TestComicRepo(t *testing.T) {
	var bookCount int
	if err := db.Read().QueryRow(`SELECT COUNT(*) FROM comics`).Scan(&bookCount); err != nil {
		t.Fatalf("统计漫画总数失败: %v", err)
	}

	infos, err := comic_repo.GetAllComicInfos()
	if err != nil || len(infos) != bookCount {
		t.Fatalf("漫画列表不符: %d/%d err=%v", len(infos), bookCount, err)
	}
	var withChapters *model.ComicInfo
	for i := range infos {
		if infos[i].ChapterCount > 0 {
			withChapters = &infos[i]
			break
		}
	}
	if withChapters == nil {
		t.Skip("跳过：库中没有含章节的漫画")
	}

	chapters, err := comic_repo.GetChaptersWithComicID(withChapters.ID)
	if err != nil || len(chapters) == 0 {
		t.Fatalf("章节列表失败: %v", err)
	}
	first := chapters[0]
	if len(first.DirName) < 5 || first.DirName[3] != '_' {
		t.Fatalf("dir_name 投影不符: %q", first.DirName)
	}
	if first.ID == "" || first.ComicID != withChapters.ID {
		t.Fatalf("章节 ID 投影不符: %+v", first)
	}

	images, err := comic_repo.GetImagesWithComicID(first.ID)
	if err != nil {
		t.Fatalf("图片清单失败: %v", err)
	}
	if len(images) > 0 && (images[0].Path == "" || images[0].Width <= 0) {
		t.Fatalf("图片投影不符: %+v", images[0])
	}

	manifest, err := comic_repo.GetComicAllChaptersAndImages(withChapters.ID)
	if err != nil || len(manifest) != len(chapters) {
		t.Fatalf("整本漫画查询不符: %d/%d err=%v", len(manifest), len(chapters), err)
	}
	var imagesInManifest int
	for i, chapter := range manifest {
		if chapter.ID != chapters[i].ID || chapter.ImageCount != len(chapter.Images) {
			t.Fatalf("章节顺序或图片数不一致: %+v", chapter)
		}
		imagesInManifest += chapter.ImageCount
	}
	if withChapters.ChapterCount != len(manifest) || withChapters.ImageCount != imagesInManifest {
		t.Fatalf("漫画总览计数与下载清单不一致: %+v", withChapters)
	}

	// 管理字段写入（在副本上操作）
	target := !withChapters.IsPublic
	if err := comic_repo.UpdateComicMeta(withChapters.ID, model.UpdateComicRequest{IsPublic: &target}); err != nil {
		t.Fatalf("更新漫画元数据失败: %v", err)
	}
	after, err := comic_repo.GetAllComicInfos()
	if err != nil {
		t.Fatalf("重新读取漫画列表失败: %v", err)
	}
	for _, info := range after {
		if info.ID == withChapters.ID && info.IsPublic != target {
			t.Fatalf("is_public 未生效: %+v", info)
		}
	}
}

// 时间列往返

func TestTimestampRoundTrip(t *testing.T) {
	var raw string
	if err := db.Read().QueryRow(`SELECT captured_at FROM media_assets LIMIT 1`).Scan(&raw); err != nil {
		t.Fatalf("读取时间列失败: %v", err)
	}
	if len(raw) != len("2006-01-02 15:04:05.000") {
		t.Fatalf("时间列格式不符（应为定宽毫秒文本）: %q", raw)
	}

	mediaID := sampleMediaID(t)
	got, err := gallery_repo.FetchMediaAssetByID(mediaID)
	if err != nil || got == nil {
		t.Fatalf("读取媒体失败: %v", err)
	}
	if got.CapturedAt.Time().IsZero() || got.CreatedAt.Time().IsZero() {
		t.Fatalf("时间字段未解析: %+v", got)
	}
	if got.CapturedAt.Time().Location() != time.Local {
		t.Fatalf("时间应按本机时区解析: %v", got.CapturedAt.Time().Location())
	}
}

// 事务回滚

func TestWriteRollback(t *testing.T) {
	mediaID := sampleMediaID(t)
	message := "回滚用例"

	ctx, cancel := db.GetDefaultCtx()
	defer cancel()
	err := db.Tx(ctx, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx,
			`UPDATE media_assets SET message = ? WHERE id = ?`, message, mediaID); err != nil {
			return err
		}
		return io.ErrUnexpectedEOF // 触发回滚
	})
	if err == nil {
		t.Fatal("事务内报错应返回错误")
	}
	got, err := gallery_repo.FetchMediaAssetByID(mediaID)
	if err != nil {
		t.Fatalf("读取媒体失败: %v", err)
	}
	if got.Message == message {
		t.Fatal("事务失败后写入未回滚")
	}
}

// 任务行唯一性

// TestAiJobUniqueness 同一 (能力, 媒体) 只能有一行任务：重复入队、单项和
// 全量重生成都不得多生成记录（否则进度统计与"已入队"判定都会被放大）。
//
// 放在文件末尾：其中的全量重生成会清空该能力的产物，只在库副本上执行。
func TestAiJobUniqueness(t *testing.T) {
	var mediaIDs []uuid.UUID
	rows, err := db.Read().Query(
		`SELECT id FROM media_assets WHERE is_deleted = 0 ORDER BY captured_at DESC LIMIT 200`)
	if err != nil {
		t.Fatalf("取样本媒体失败: %v", err)
	}
	for rows.Next() {
		var raw string
		if err := rows.Scan(&raw); err != nil {
			rows.Close()
			t.Fatalf("扫描媒体失败: %v", err)
		}
		id, _ := uuid.Parse(raw)
		mediaIDs = append(mediaIDs, id)
	}
	rows.Close()
	if len(mediaIDs) == 0 {
		t.Skip("跳过：库中没有媒体")
	}

	const capability = model.CapVLM
	// 清干净起点：把该能力的任务行退回到待处理，便于按计数断言
	if _, err := ai_repo.RegenerateMedia(capability, mediaIDs, "sig-a"); err != nil {
		t.Fatalf("重置任务失败: %v", err)
	}

	countFor := func() int {
		var n int
		if err := db.Read().QueryRow(
			`SELECT COUNT(*) FROM jobs WHERE capability = ?`, capability).Scan(&n); err != nil {
			t.Fatalf("统计任务失败: %v", err)
		}
		return n
	}

	// 同一批重复入队（含换指纹）不得新增行
	before := countFor()
	if _, err := ai_repo.Enqueue(capability, mediaIDs, "sig-a"); err != nil {
		t.Fatalf("重复入队失败: %v", err)
	}
	if _, err := ai_repo.Enqueue(capability, mediaIDs, "sig-b"); err != nil {
		t.Fatalf("换指纹重复入队失败: %v", err)
	}
	if _, err := ai_repo.RegenerateMedia(capability, mediaIDs, "sig-b"); err != nil {
		t.Fatalf("重复重生成失败: %v", err)
	}
	if after := countFor(); after != before {
		t.Fatalf("重复入队/重生成多生成了任务行: %d -> %d", before, after)
	}

	// 全量重生成：未删除媒体的任务行数应等于媒体总数，且仍无重复
	cleared, enqueued, err := ai_repo.Regenerate(capability, "sig-d", 100)
	if err != nil {
		t.Fatalf("全量重生成失败: %v", err)
	}
	if cleared < 0 || enqueued <= 0 {
		t.Fatalf("全量重生成结果异常: cleared=%d enqueued=%d", cleared, enqueued)
	}
	var mediaTotal int
	if err := db.Read().QueryRow(
		`SELECT COUNT(*) FROM media_assets WHERE is_deleted = 0`).Scan(&mediaTotal); err != nil {
		t.Fatalf("统计媒体失败: %v", err)
	}
	var alive int
	if err := db.Read().QueryRow(`
		SELECT COUNT(*) FROM jobs j JOIN media_assets m ON m.id = j.media_id
		WHERE j.capability = ? AND m.is_deleted = 0`, capability).Scan(&alive); err != nil {
		t.Fatalf("统计未删除媒体的任务失败: %v", err)
	}
	if alive != mediaTotal {
		t.Fatalf("全量重生成后未删除媒体的任务行数应等于媒体总数: %d != %d", alive, mediaTotal)
	}
	before = countFor()

	// 补处理：此时全部未删除媒体都已有任务行，不应再插入
	// （放在全量重生成之后，否则补处理本来就会为尚未入队的媒体补行）
	if _, err := ai_repo.EnqueueMissing(capability, 1000, "sig-d", 100); err != nil {
		t.Fatalf("补处理失败: %v", err)
	}
	if after := countFor(); after != before {
		t.Fatalf("补处理多生成了任务行: %d -> %d", before, after)
	}

	// 全局兜底：任何能力都不允许出现重复行
	var duplicates int
	if err := db.Read().QueryRow(`
		SELECT COUNT(*) FROM (
			SELECT capability, media_id FROM jobs GROUP BY capability, media_id HAVING COUNT(*) > 1
		)`).Scan(&duplicates); err != nil {
		t.Fatalf("统计重复任务失败: %v", err)
	}
	if duplicates != 0 {
		t.Fatalf("存在 %d 组重复的 (能力, 媒体) 任务行", duplicates)
	}
}

func TestGalleryLargeMediaSelection(t *testing.T) {
	ctx := t.Context()
	const count = dbutil.QueryChunk + 1
	ids := make([]uuid.UUID, count)
	keys := make([]string, count)
	if err := db.Tx(ctx, func(tx *sql.Tx) error {
		for i := range ids {
			ids[i] = uuid.New()
			keys[i] = ids[i].String()
			if _, err := tx.ExecContext(ctx, `INSERT INTO media_assets (id, file_path, hash, size_bytes, captured_at)
				VALUES (?, ?, ?, ?, '2024-06-01 12:00:00.000')`, ids[i], keys[i]+".jpg", ids[i][:], i); err != nil {
				return err
			}
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	tag, err := gallery_repo.CreateTag(uuid.NewString(), nil)
	if err != nil {
		t.Fatal(err)
	}
	if n, err := gallery_repo.AddRemoveMediaTags(ids, []uuid.UUID{tag.ID}, nil); err != nil || n != count {
		t.Fatalf("添加标签关联：n=%d, err=%v", n, err)
	}
	assets, links, total, err := gallery_repo.FetchMediaAssetsByQuery(ctx, model.MediaQueryParams{
		IDs: strings.Join(keys, ","), TagIDs: tag.ID.String(), SortBy: "size_bytes", Limit: 1,
	})
	if err != nil || total != count || len(assets) != 1 || assets[0].ID != ids[count-1] || len(links) != 1 {
		t.Fatalf("媒体筛选、分页或标签关联错误：assets=%d, links=%d, total=%d, err=%v", len(assets), len(links), total, err)
	}
	if n, err := gallery_repo.AddRemoveMediaTags(ids, nil, []uuid.UUID{tag.ID}); err != nil || n != count {
		t.Fatalf("移除标签关联：n=%d, err=%v", n, err)
	}
	patched, err := gallery_repo.PatchMediaAssets(gallery_repo.MediaPatch{MediaIDs: ids, MarkProcessed: true})
	if err != nil || len(patched) != count {
		t.Fatalf("批量标记：n=%d, err=%v", len(patched), err)
	}
	for _, asset := range patched {
		if asset.SyncCount != 1 {
			t.Fatalf("媒体 %s 的处理次数 = %d", asset.ID, asset.SyncCount)
		}
	}
}
