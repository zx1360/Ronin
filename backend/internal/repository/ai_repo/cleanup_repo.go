package ai_repo

// 清理能力（cleanup）的媒体证据读取、删除候选读写与队列进度统计。

import (
	"context"
	"database/sql"
	"errors"

	"github.com/google/uuid"

	"monarch/internal/model"
	"monarch/internal/service/db"
)

// enqueueFilter 为 cleanup 能力附加媒体类型（仅图/视频或未识别 MIME）与去重忽略排除条件。
func enqueueFilter(capability string) string {
	if capability != model.CapCleanup {
		return ""
	}
	return ` AND (COALESCE(m.mime_type, '') = '' OR m.mime_type LIKE 'image/%' OR m.mime_type LIKE 'video/%')
	         AND NOT EXISTS (SELECT 1 FROM duplicate_ignores i WHERE i.media_id = m.id)`
}

// CleanupEvidence 提供给清理判定模型的单条媒体摘要证据。
type CleanupEvidence struct {
	Caption string `json:"caption,omitempty"`
	Text    string `json:"text,omitempty"`
	HasFace bool   `json:"has_face,omitempty"`
}

// ReadCleanupEvidence 读取未删除且未被忽略媒体的清理证据（截断后的描述、OCR 文本与人脸标记）；
// 媒体不符合清理条件时第二个返回值为 false。
func ReadCleanupEvidence(ctx context.Context, id uuid.UUID) (CleanupEvidence, bool, error) {
	var evidence CleanupEvidence
	err := db.Read().QueryRowContext(ctx, `
		SELECT COALESCE(substr(a.caption, 1, 320), ''), COALESCE(substr(a.ocr_text, 1, 500), ''),
		       EXISTS (SELECT 1 FROM faces f WHERE f.media_id = m.id)
		FROM media_assets m LEFT JOIN media_ai a ON a.media_id = m.id
		WHERE m.id = ? AND m.is_deleted = 0`+enqueueFilter(model.CapCleanup), id).
		Scan(&evidence.Caption, &evidence.Text, &evidence.HasFace)
	if errors.Is(err, sql.ErrNoRows) {
		return evidence, false, nil
	}
	return evidence, err == nil, err
}

// SaveDeletionCandidate 写入或更新媒体的删除候选理由；reason 为空时删除候选记录。
func SaveDeletionCandidate(ctx context.Context, id uuid.UUID, reason string) error {
	if reason == "" {
		_, err := db.Exec(ctx, `DELETE FROM deletion_candidates WHERE media_id = ?`, id)
		return err
	}
	_, err := db.Exec(ctx, `
		INSERT INTO deletion_candidates(media_id, reason) VALUES (?, ?)
		ON CONFLICT(media_id) DO UPDATE SET reason = excluded.reason`, id, reason)
	return err
}

// DeletionCandidate 表示一条待人工复核的清理删除候选记录。
type DeletionCandidate struct {
	MediaID uuid.UUID
	Reason  string
}

// ListDeletionCandidates 分页列出未删除且未被忽略媒体的删除候选，按 media_id 稳定排序。
func ListDeletionCandidates(ctx context.Context, limit, offset int) ([]DeletionCandidate, error) {
	rows, err := db.Read().QueryContext(ctx, `
		SELECT d.media_id, d.reason
		FROM deletion_candidates d JOIN media_assets m ON m.id = d.media_id
		WHERE m.is_deleted = 0
		  AND NOT EXISTS (SELECT 1 FROM duplicate_ignores i WHERE i.media_id = m.id)
		ORDER BY d.media_id LIMIT ? OFFSET ?`, limit, offset)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var candidates []DeletionCandidate
	for rows.Next() {
		var item DeletionCandidate
		if err := rows.Scan(&item.MediaID, &item.Reason); err != nil {
			return nil, err
		}
		candidates = append(candidates, item)
	}
	return candidates, rows.Err()
}

// CleanupProgress 返回 cleanup 能力在任务队列中的各状态计数。
func CleanupProgress(ctx context.Context) (model.AiCapabilityStat, error) {
	progress := model.AiCapabilityStat{Capability: model.CapCleanup}
	err := db.Read().QueryRowContext(ctx, `
		SELECT COUNT(*) FILTER (WHERE status = 'pending'), COUNT(*) FILTER (WHERE status = 'running'),
		       COUNT(*) FILTER (WHERE status = 'done'), COUNT(*) FILTER (WHERE status = 'failed'), COUNT(*)
		FROM jobs WHERE capability = ?`, model.CapCleanup).
		Scan(&progress.Pending, &progress.Running, &progress.Done, &progress.Failed, &progress.Total)
	return progress, err
}
