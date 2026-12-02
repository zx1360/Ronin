package ai_repo

// AI 任务队列（jobs）的入队、认领、状态流转、重生成与队列统计。

import (
	"context"
	"database/sql"
	"fmt"
	"strings"
	"time"

	"github.com/google/uuid"

	"monarch/internal/dbutil"
	"monarch/internal/model"
	"monarch/internal/service/db"
)

// 单条 INSERT 内联的最大元组数：避免大列表触发 SQLite 的参数上限。
const insertChunk = 200

// ClaimedJob 一次认领到的任务（任务 ID + 目标媒体）。
type ClaimedJob struct {
	JobID   int64
	MediaID uuid.UUID
}

// Enqueue 为指定媒体批量入队某能力（重复入队幂等，已存在的任务行不变）。
//
// inputSig 为空表示调用方不声明输入档位/执行者。
func Enqueue(capability string, mediaIDs []uuid.UUID, inputSig string) (int64, error) {
	if len(mediaIDs) == 0 {
		return 0, nil
	}
	ctx, cancel := db.GetLongCtx()
	defer cancel()
	if err := ensureSchema(ctx); err != nil {
		return 0, err
	}

	var inserted int64
	err := db.Tx(ctx, func(tx *sql.Tx) error {
		for start := 0; start < len(mediaIDs); start += insertChunk {
			end := start + insertChunk
			if end > len(mediaIDs) {
				end = len(mediaIDs)
			}
			chunk := mediaIDs[start:end]
			values := make([]string, 0, len(chunk))
			args := make([]any, 0, len(chunk)*3)
			for _, id := range chunk {
				values = append(values, "(?, ?, ?)")
				args = append(args, capability, id, inputSig)
			}
			res, err := tx.ExecContext(ctx,
				`INSERT INTO jobs (capability, media_id, input_sig) VALUES `+strings.Join(values, ", ")+
					` ON CONFLICT (capability, media_id) DO NOTHING`, args...)
			if err != nil {
				return fmt.Errorf("入队 AI 任务失败: %w", err)
			}
			n, _ := res.RowsAffected()
			inserted += n
		}
		return nil
	})
	return inserted, err
}

// EnqueueMissing 为"尚无该能力任务行"的未删除媒体批量入队，最多 limit 条。
//
// 这是入库自动触发的唯一入口：定时 reconcile 调用它，插入时幂等，
// 因此媒体何时入库、以何种方式入库都不影响最终一致性。
func EnqueueMissing(capability string, limit int, priority int, inputSig string) (int64, error) {
	ctx, cancel := db.GetLongCtx()
	defer cancel()
	if err := ensureSchema(ctx); err != nil {
		return 0, err
	}

	res, err := db.Exec(ctx, `
		INSERT INTO jobs (capability, media_id, priority, input_sig)
		SELECT ?, m.id, ?, ?
		FROM media_assets m
		WHERE m.is_deleted = 0`+enqueueFilter(capability)+`
		  AND NOT EXISTS (
		      SELECT 1 FROM jobs j WHERE j.capability = ? AND j.media_id = m.id
		  )
		ORDER BY m.captured_at
		LIMIT ?
		ON CONFLICT (capability, media_id) DO NOTHING`, capability, priority, inputSig, capability, limit)
	if err != nil {
		return 0, fmt.Errorf("补充入队 AI 任务失败: %w", err)
	}
	n, _ := res.RowsAffected()
	return n, nil
}

// CountStaleInput 统计该能力下输入档位/执行者已变、待重排的任务数。
func CountStaleInput(capability, inputSig string) (int, error) {
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()
	if err := ensureSchema(ctx); err != nil {
		return 0, err
	}
	var n int
	err := db.Read().QueryRowContext(ctx, `
		SELECT COUNT(*) FROM jobs
		WHERE capability = ? AND status IN ('done', 'failed')
		  AND input_sig IS NOT NULL AND input_sig <> ?`, capability, inputSig).Scan(&n)
	if err != nil {
		return 0, fmt.Errorf("统计待重排任务失败: %w", err)
	}
	return n, nil
}

// Regenerate 全量重生成某能力：先清掉该能力的既有产物，再把全部未删除媒体排队重算。
//
// 这是显式的破坏性操作（调用方必须二次确认）：清产物期间该能力的检索/筛选结果为空，
// 但换向量模型、换 VLM 模型或需要彻底重算时，这是唯一能让结果干净的路径。
// 只影响指定能力，其它能力的产物不受任何影响。
func Regenerate(capability string, inputSig string, priority int) (cleared int64, enqueued int64, err error) {
	ctx, cancel := db.GetLongCtx()
	defer cancel()
	if err := ensureSchema(ctx); err != nil {
		return 0, 0, err
	}

	err = db.Tx(ctx, func(tx *sql.Tx) error {
		var clearErr error
		if cleared, clearErr = clearCapabilityResults(ctx, tx, capability); clearErr != nil {
			return clearErr
		}
		// 任务行全部回到待处理：已存在的行不会因 INSERT 而更新，需显式重置
		if _, err := tx.ExecContext(ctx, `
			UPDATE jobs
			SET status = 'pending', attempts = 0, last_error = NULL,
			    started_at = NULL, finished_at = NULL, input_sig = ?
			WHERE capability = ?`, inputSig, capability); err != nil {
			return fmt.Errorf("重置任务状态失败: %w", err)
		}
		// 为"尚无任务行"的媒体补行；已有的行上一步已重置
		if _, err := tx.ExecContext(ctx, `
			INSERT INTO jobs (capability, media_id, priority, input_sig)
			SELECT ?, m.id, ?, ?
			FROM media_assets m
			WHERE m.is_deleted = 0`+enqueueFilter(capability)+`
			  AND NOT EXISTS (
			      SELECT 1 FROM jobs j WHERE j.capability = ? AND j.media_id = m.id
			  )
			ON CONFLICT (capability, media_id) DO NOTHING`,
			capability, priority, inputSig, capability); err != nil {
			return fmt.Errorf("全量入队失败: %w", err)
		}
		// 任务总数 = 重置的行数 + 新增的行数
		var total int64
		if err := tx.QueryRowContext(ctx,
			`SELECT COUNT(*) FROM jobs WHERE capability = ?`, capability).Scan(&total); err != nil {
			return fmt.Errorf("统计重生成任务失败: %w", err)
		}
		enqueued = total
		return nil
	})
	return cleared, enqueued, err
}

// RegenerateMedia 只对指定媒体重新入队（批量重算的轻量入口，不清全库产物）。
//
// 任务行会被重置为待处理并写入最新签名；尚无任务行的媒体补一行。
func RegenerateMedia(capability string, mediaIDs []uuid.UUID, inputSig string) (int64, error) {
	if len(mediaIDs) == 0 {
		return 0, nil
	}
	ctx, cancel := db.GetLongCtx()
	defer cancel()
	if err := ensureSchema(ctx); err != nil {
		return 0, err
	}

	var affected int64
	err := db.Tx(ctx, func(tx *sql.Tx) error {
		for start := 0; start < len(mediaIDs); start += insertChunk {
			chunk := mediaIDs[start:min(start+insertChunk, len(mediaIDs))]
			res, err := tx.ExecContext(ctx, `
				UPDATE jobs
				SET status = 'pending', attempts = 0, last_error = NULL,
				    started_at = NULL, finished_at = NULL, input_sig = ?
				WHERE capability = ? AND media_id IN (`+dbutil.Placeholders(len(chunk))+`)`,
				append([]any{inputSig, capability}, dbutil.Args(chunk)...)...)
			if err != nil {
				return fmt.Errorf("重置指定媒体任务失败: %w", err)
			}
			n, _ := res.RowsAffected()
			affected += n

			values := make([]string, 0, len(chunk))
			args := make([]any, 0, len(chunk)*3)
			for _, id := range chunk {
				values = append(values, "(?, ?, ?)")
				args = append(args, capability, id, inputSig)
			}
			res, err = tx.ExecContext(ctx,
				`INSERT INTO jobs (capability, media_id, input_sig) VALUES `+strings.Join(values, ", ")+
					` ON CONFLICT (capability, media_id) DO NOTHING`, args...)
			if err != nil {
				return fmt.Errorf("入队 AI 任务失败: %w", err)
			}
			inserted, _ := res.RowsAffected()
			affected += inserted
		}
		return nil
	})
	return affected, err
}

// clearCapabilityResults 清除某能力的既有产物（只动该能力自己的列/表）。
func clearCapabilityResults(ctx context.Context, tx *sql.Tx, capability string) (int64, error) {
	switch capability {
	case model.CapPHash:
		res, err := tx.ExecContext(ctx,
			`UPDATE media_ai SET phash = NULL, phash_input_sig = NULL WHERE phash IS NOT NULL`)
		return rowsAffected(res, err, "清除感知哈希失败")
	case model.CapOCR:
		res, err := tx.ExecContext(ctx,
			`UPDATE media_ai SET ocr_text = NULL, ocr_input_sig = NULL WHERE ocr_text IS NOT NULL`)
		return rowsAffected(res, err, "清除 OCR 结果失败")
	case model.CapVLM:
		res, err := tx.ExecContext(ctx,
			`UPDATE media_ai SET caption = NULL, caption_input_sig = NULL WHERE caption IS NOT NULL`)
		if err != nil {
			return 0, fmt.Errorf("清除 VLM 结果失败: %w", err)
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM media_ai_tags`); err != nil {
			return 0, fmt.Errorf("清除 AI 标签失败: %w", err)
		}
		return rowsAffected(res, nil, "")
	case model.CapCleanup:
		res, err := tx.ExecContext(ctx, `DELETE FROM deletion_candidates`)
		return rowsAffected(res, err, "清除删除候选失败")
	case model.CapEmbed:
		res, err := tx.ExecContext(ctx, `DELETE FROM embeddings`)
		return rowsAffected(res, err, "清除图像向量失败")
	case model.CapFace:
		// 新检测逐个替换旧结果，保留能够匹配到的人工归组。
		return 0, nil
	default:
		return 0, fmt.Errorf("未知能力: %s", capability)
	}
}

// rowsAffected 统一处理 Exec 结果与错误。
func rowsAffected(res sql.Result, err error, message string) (int64, error) {
	if err != nil {
		return 0, fmt.Errorf("%s: %w", message, err)
	}
	n, _ := res.RowsAffected()
	return n, nil
}

// Claim 原子认领至多 limit 条待处理任务（pending → running，attempts+1）。
func Claim(capability string, limit int) ([]ClaimedJob, error) {
	ctx, cancel := db.GetLongCtx()
	defer cancel()
	if err := ensureSchema(ctx); err != nil {
		return nil, err
	}

	claimed := []ClaimedJob{}
	err := db.Tx(ctx, func(tx *sql.Tx) error {
		claimed = claimed[:0]
		rows, err := tx.QueryContext(ctx, `
			UPDATE jobs
			SET status = 'running', attempts = attempts + 1,
			    started_at = strftime('%Y-%m-%d %H:%M:%f', 'now', 'localtime'), last_error = NULL
			WHERE id IN (
				SELECT id FROM jobs
				WHERE capability = ? AND status = 'pending'
				ORDER BY priority, id
				LIMIT ?
			)
			RETURNING id, media_id`, capability, limit)
		if err != nil {
			return fmt.Errorf("认领 AI 任务失败: %w", err)
		}
		defer rows.Close()
		for rows.Next() {
			var item ClaimedJob
			if err := rows.Scan(&item.JobID, &item.MediaID); err != nil {
				return fmt.Errorf("扫描认领结果失败: %w", err)
			}
			claimed = append(claimed, item)
		}
		return rows.Err()
	})
	if err != nil {
		return nil, err
	}
	return claimed, nil
}

// FinishDone 标记任务成功完成，并记录本次使用的输入档位/执行者指纹。
func FinishDone(jobIDs []int64, inputSig string) error {
	if len(jobIDs) == 0 {
		return nil
	}
	ctx, cancel := db.GetLongCtx()
	defer cancel()
	return db.Tx(ctx, func(tx *sql.Tx) error {
		for start := 0; start < len(jobIDs); start += insertChunk {
			chunk := jobIDs[start:min(start+insertChunk, len(jobIDs))]
			if _, err := tx.ExecContext(ctx, `
				UPDATE jobs
				SET status = 'done', finished_at = strftime('%Y-%m-%d %H:%M:%f', 'now', 'localtime'),
				    last_error = NULL, input_sig = ?
				WHERE id IN (`+dbutil.Placeholders(len(chunk))+`)`,
				append([]any{inputSig}, dbutil.Args(chunk)...)...); err != nil {
				return fmt.Errorf("更新任务完成状态失败: %w", err)
			}
		}
		return nil
	})
}

// FinishFailed 记录失败；未超过 maxAttempts 时退回 pending 等待重试，否则置为 failed。
func FinishFailed(jobIDs []int64, errMsg string, maxAttempts int, inputSig string) error {
	if len(jobIDs) == 0 {
		return nil
	}
	errs := make(map[int64]string, len(jobIDs))
	for _, id := range jobIDs {
		errs[id] = errMsg
	}
	return FinishFailedEach(errs, maxAttempts, inputSig)
}

// FinishFailedEach 按任务记录各自失败原因（按截断后的错误文本分组批更新，避免单条错误覆盖整批）。
func FinishFailedEach(errs map[int64]string, maxAttempts int, inputSig string) error {
	if len(errs) == 0 {
		return nil
	}
	byMsg := make(map[string][]int64)
	for id, msg := range errs {
		clipped := dbutil.TruncateRunes(msg, 1000)
		byMsg[clipped] = append(byMsg[clipped], id)
	}
	ctx, cancel := db.GetLongCtx()
	defer cancel()
	return db.Tx(ctx, func(tx *sql.Tx) error {
		for clipped, jobIDs := range byMsg {
			for start := 0; start < len(jobIDs); start += insertChunk {
				chunk := jobIDs[start:min(start+insertChunk, len(jobIDs))]
				if _, err := tx.ExecContext(ctx, `
					UPDATE jobs
					SET last_error = ?,
					    input_sig = ?,
					    status = CASE WHEN attempts < ? THEN 'pending' ELSE 'failed' END,
					    started_at = CASE WHEN attempts < ? THEN NULL ELSE started_at END,
					    finished_at = CASE WHEN attempts < ?
					                       THEN NULL
					                       ELSE strftime('%Y-%m-%d %H:%M:%f', 'now', 'localtime') END
					WHERE id IN (`+dbutil.Placeholders(len(chunk))+`)`,
					append([]any{clipped, inputSig, maxAttempts, maxAttempts, maxAttempts},
						dbutil.Args(chunk)...)...); err != nil {
					return fmt.Errorf("更新任务失败状态失败: %w", err)
				}
			}
		}
		return nil
	})
}

// ReleaseRunning 把 running 退回 pending（中断/停机时使用，撤销本次认领计数）。
func ReleaseRunning(jobIDs []int64) error {
	if len(jobIDs) == 0 {
		return nil
	}
	ctx, cancel := db.GetLongCtx()
	defer cancel()
	return db.Tx(ctx, func(tx *sql.Tx) error {
		for start := 0; start < len(jobIDs); start += insertChunk {
			chunk := jobIDs[start:min(start+insertChunk, len(jobIDs))]
			if _, err := tx.ExecContext(ctx, `
				UPDATE jobs SET status = 'pending', attempts = MAX(attempts - 1, 0), started_at = NULL
				WHERE status = 'running' AND id IN (`+dbutil.Placeholders(len(chunk))+`)`,
				dbutil.Args(chunk)...); err != nil {
				return fmt.Errorf("释放任务失败: %w", err)
			}
		}
		return nil
	})
}

// RecoverStaleRunning 回收超过 staleAfter 仍处于 running 的任务（进程崩溃后的孤儿）。
func RecoverStaleRunning(staleAfter time.Duration, maxAttempts int) (int64, error) {
	ctx, cancel := db.GetLongCtx()
	defer cancel()
	if err := ensureSchema(ctx); err != nil {
		return 0, err
	}
	cutoff := dbutil.TS(time.Now().Add(-staleAfter))
	res, err := db.Exec(ctx, `
		UPDATE jobs
		SET status = CASE WHEN attempts < ? THEN 'pending' ELSE 'failed' END,
		    started_at = NULL,
		    last_error = COALESCE(last_error, '进程中断，任务已回收')
		WHERE status = 'running' AND started_at < ?`, maxAttempts, cutoff)
	if err != nil {
		return 0, fmt.Errorf("回收孤儿任务失败: %w", err)
	}
	n, _ := res.RowsAffected()
	return n, nil
}

// RetryFailed 把失败任务重置为待处理（attempts 归零）；mediaIDs 为空表示全部。
func RetryFailed(capability string, mediaIDs []uuid.UUID) (int64, error) {
	ctx, cancel := db.GetLongCtx()
	defer cancel()
	if err := ensureSchema(ctx); err != nil {
		return 0, err
	}

	if len(mediaIDs) == 0 {
		query := `UPDATE jobs SET status = 'pending', attempts = 0, last_error = NULL,
		          started_at = NULL, finished_at = NULL WHERE status = 'failed'`
		args := []any{}
		if capability != "" {
			query += " AND capability = ?"
			args = append(args, capability)
		}
		res, err := db.Exec(ctx, query, args...)
		if err != nil {
			return 0, fmt.Errorf("重试失败任务失败: %w", err)
		}
		n, _ := res.RowsAffected()
		return n, nil
	}

	var total int64
	err := db.Tx(ctx, func(tx *sql.Tx) error {
		for start := 0; start < len(mediaIDs); start += insertChunk {
			chunk := mediaIDs[start:min(start+insertChunk, len(mediaIDs))]
			query := `UPDATE jobs SET status = 'pending', attempts = 0, last_error = NULL,
			          started_at = NULL, finished_at = NULL WHERE status = 'failed'`
			args := []any{}
			if capability != "" {
				query += " AND capability = ?"
				args = append(args, capability)
			}
			query += " AND media_id IN (" + dbutil.Placeholders(len(chunk)) + ")"
			args = append(args, dbutil.Args(chunk)...)
			res, err := tx.ExecContext(ctx, query, args...)
			if err != nil {
				return fmt.Errorf("重试失败任务失败: %w", err)
			}
			n, _ := res.RowsAffected()
			total += n
		}
		return nil
	})
	return total, err
}

// FailedJob 一条失败任务及其媒体信息（供界面回答"到底哪些文件处理失败了"）。
type FailedJob struct {
	JobID      int64  `json:"job_id"`
	Capability string `json:"capability"`
	MediaID    string `json:"media_id"`
	Attempts   int    `json:"attempts"`
	LastError  string `json:"last_error"`
	UpdatedAt  string `json:"updated_at"`
	FilePath   string `json:"file_path"`
	MimeType   string `json:"mime_type"`
	IsDeleted  bool   `json:"is_deleted"`
	// ThumbPath 缩略图相对路径；为空表示该媒体没有缩略图（界面据此跳过请求）
	ThumbPath *string `json:"thumb_path"`
}

// ListFailures 查询失败任务（capability 为空表示全部能力），附带媒体路径与软删除标记。
func ListFailures(capability string, limit, offset int) ([]FailedJob, int, error) {
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()
	if err := ensureSchema(ctx); err != nil {
		return nil, 0, err
	}

	where := "j.status = 'failed'"
	args := []any{}
	if capability != "" {
		where += " AND j.capability = ?"
		args = append(args, capability)
	}

	var total int
	if err := db.Read().QueryRowContext(ctx,
		`SELECT COUNT(*) FROM jobs j WHERE `+where, args...).Scan(&total); err != nil {
		return nil, 0, fmt.Errorf("统计失败任务失败: %w", err)
	}

	rows, err := db.Read().QueryContext(ctx, `
		SELECT j.id, j.capability, j.media_id, j.attempts, COALESCE(j.last_error, ''),
		       COALESCE(j.updated_at, ''), m.file_path, COALESCE(m.mime_type, ''),
		       m.is_deleted, m.thumb_path
		FROM jobs j
		JOIN media_assets m ON m.id = j.media_id
		WHERE `+where+`
		ORDER BY j.updated_at DESC, j.id DESC
		LIMIT ? OFFSET ?`, append(args, limit, offset)...)
	if err != nil {
		return nil, 0, fmt.Errorf("查询失败任务失败: %w", err)
	}
	defer rows.Close()

	items := []FailedJob{}
	for rows.Next() {
		var item FailedJob
		if err := rows.Scan(&item.JobID, &item.Capability, &item.MediaID, &item.Attempts,
			&item.LastError, &item.UpdatedAt, &item.FilePath, &item.MimeType,
			&item.IsDeleted, &item.ThumbPath); err != nil {
			return nil, 0, fmt.Errorf("扫描失败任务失败: %w", err)
		}
		items = append(items, item)
	}
	return items, total, rows.Err()
}

// Stats 返回各能力的队列计数（按 model.AllCapabilities 顺序补齐缺失项）。
func Stats() ([]model.AiCapabilityStat, error) {
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	stats := make([]model.AiCapabilityStat, len(model.AllCapabilities))
	byCap := make(map[string]int, len(stats))
	for i, c := range model.AllCapabilities {
		stats[i].Capability = c
		byCap[c] = i
	}

	if err := ensureSchema(ctx); err != nil {
		return nil, err
	}

	rows, err := db.Read().QueryContext(ctx, `
		SELECT capability, status, COUNT(*)
		FROM jobs GROUP BY capability, status`)
	if err != nil {
		return nil, fmt.Errorf("统计任务队列失败: %w", err)
	}
	defer rows.Close()

	for rows.Next() {
		var capability, status string
		var count int
		if err := rows.Scan(&capability, &status, &count); err != nil {
			return nil, fmt.Errorf("扫描队列统计失败: %w", err)
		}
		i, ok := byCap[capability]
		if !ok {
			continue
		}
		stat := &stats[i]
		stat.Total += count
		switch status {
		case "pending":
			stat.Pending = count
		case "running":
			stat.Running = count
		case "done":
			stat.Done = count
		case "failed":
			stat.Failed = count
		}
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}

	return stats, nil
}

// ListJobs 查询任务列表（capability/status 为空表示不过滤）。
func ListJobs(capability, status string, limit, offset int) ([]model.AiJob, int, error) {
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	where := "TRUE"
	args := []any{}
	if capability != "" {
		where += " AND capability = ?"
		args = append(args, capability)
	}
	if status != "" {
		where += " AND status = ?"
		args = append(args, status)
	}

	var total int
	if err := db.Read().QueryRowContext(ctx,
		"SELECT COUNT(*) FROM jobs WHERE "+where, args...).Scan(&total); err != nil {
		return nil, 0, fmt.Errorf("统计任务失败: %w", err)
	}

	query := fmt.Sprintf(`
		SELECT id, capability, media_id, status, priority, attempts, last_error,
		       input_sig, started_at, finished_at, created_at, updated_at
		FROM jobs WHERE %s
		ORDER BY updated_at DESC, id DESC
		LIMIT ? OFFSET ?`, where)

	rows, err := db.Read().QueryContext(ctx, query, append(args, limit, offset)...)
	if err != nil {
		return nil, 0, fmt.Errorf("查询任务失败: %w", err)
	}
	defer rows.Close()

	jobs := []model.AiJob{}
	for rows.Next() {
		var job model.AiJob
		if err := rows.Scan(&job.ID, &job.Capability, &job.MediaID, &job.Status,
			&job.Priority, &job.Attempts, &job.LastError, &job.InputSig, &job.StartedAt,
			&job.FinishedAt, &job.CreatedAt, &job.UpdatedAt); err != nil {
			return nil, 0, fmt.Errorf("扫描任务行失败: %w", err)
		}
		jobs = append(jobs, job)
	}
	return jobs, total, rows.Err()
}

// PendingCapabilities 返回存在待处理任务的能力列表；每种能力只做一次索引存在性检查，不扫描历史任务或探测模型。
func PendingCapabilities(ctx context.Context) ([]string, error) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	parts := make([]string, len(model.AllCapabilities))
	args := make([]any, len(parts))
	for i, capability := range model.AllCapabilities {
		parts[i], args[i] = "(?)", capability
	}
	rows, err := db.Read().QueryContext(ctx, `WITH capabilities(name) AS (VALUES `+
		strings.Join(parts, ",")+`) SELECT name FROM capabilities WHERE EXISTS
		(SELECT 1 FROM jobs WHERE capability = name AND status = 'pending')`, args...)
	if err != nil {
		return nil, fmt.Errorf("检查待处理任务失败: %w", err)
	}
	defer rows.Close()
	var pending []string
	for rows.Next() {
		var capability string
		if err := rows.Scan(&capability); err != nil {
			return nil, err
		}
		pending = append(pending, capability)
	}
	return pending, rows.Err()
}
