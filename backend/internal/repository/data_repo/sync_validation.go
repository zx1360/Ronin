package data_repo

// 同步写入的行级字段校验、跨表引用完整性校验以及汇总表与连续打卡统计重算。

import (
	"context"
	"database/sql"
	"encoding/json"
	"strings"
	"time"
	"unicode/utf16"

	"github.com/google/uuid"

	"monarch/internal/dbutil"
	"monarch/internal/model"
)

func parseFlexDate(raw any) (time.Time, bool) {
	text, ok := raw.(string)
	if !ok || strings.TrimSpace(text) == "" {
		return time.Time{}, false
	}
	if len(text) == 10 {
		if t := dbutil.Date(text); t.Format(time.DateOnly) == text {
			return t, true
		}
	}
	t, err := dbutil.ParseTS(text)
	return t, err == nil && !t.IsZero()
}

func validateRow(name string, row map[string]any) error {
	date := "date"
	if name == "styles" {
		date = "start_date"
	}
	if name != "labels" {
		if _, ok := parseFlexDate(row[date]); !ok {
			return invalidData("缺少有效的 %s", date)
		}
	}
	if name == "labels" {
		idStr, _ := row["id"].(string)
		nameStr, _ := row["name"].(string)
		label := model.EssayLabel{ID: uuid.MustParse(idStr), Name: nameStr}
		if parent, ok := row["parent_id"].(string); ok {
			id, err := uuid.Parse(parent)
			if err != nil {
				return invalidData("无效的上级标签")
			}
			label.ParentID = &id
		}
		if strings.TrimSpace(label.Name) == "" {
			return invalidData("标签名称不能为空")
		}
		if label.ID.String() == model.HiddenEssayLabelID && (label.Name != model.HiddenEssayLabelName || label.ParentID != nil) {
			return invalidData("隐藏标签必须保留在根级")
		}
	}
	if name == "essays" {
		content, _ := row["content"].(string)
		labels, _ := row["labels"].([]any)
		images, _ := row["imgs"].([]any)
		if (strings.TrimSpace(content) == "" && len(images) == 0) || len(labels) < 1 || len(labels) > 4 {
			return invalidData("随笔需有正文或图片，且需选择 1 至 4 个标签")
		}
		// 字数按 UTF-16 码元统计，与 Dart/JS 客户端字符串长度口径一致。
		row["word_count"] = len(utf16.Encode([]rune(strings.TrimSpace(content))))
		if row["messages"] != nil {
			messages, ok := row["messages"].([]any)
			if !ok {
				return invalidData("随笔留言必须为数组")
			}
			for _, raw := range messages {
				message, ok := raw.(map[string]any)
				if !ok {
					return invalidData("无效的随笔留言")
				}
				if _, ok := message["content"].(string); !ok {
					return invalidData("留言内容必须为文本")
				}
				for _, field := range []string{"timestamp", "updated_at"} {
					if field == "updated_at" && message[field] == nil {
						continue
					}
					if _, ok := parseFlexDate(message[field]); !ok {
						return invalidData("留言缺少有效的 %s", field)
					}
				}
			}
		}
	}
	if name == "styles" {
		tasks, ok := row["tasks"].([]any)
		if !ok || len(tasks) == 0 || len(tasks) > 5 {
			return invalidData("打卡任务数量应为 1 至 5")
		}
		seen := map[string]bool{}
		for _, raw := range tasks {
			task, ok := raw.(map[string]any)
			if !ok {
				return invalidData("无效的打卡任务")
			}
			id, _ := task["id"].(string)
			title, _ := task["title"].(string)
			if _, err := uuid.Parse(id); err != nil || seen[id] || strings.TrimSpace(title) == "" {
				return invalidData("打卡任务 ID 重复或缺少 ID/标题")
			}
			seen[id] = true
			if _, ok := task["description"].(string); !ok {
				return invalidData("任务说明必须为文本")
			}
			if _, ok := task["image"].(string); !ok {
				return invalidData("任务图片路径必须为文本")
			}
		}
	}
	if mood, ok := row["mood"].(string); ok {
		switch mood {
		case "happy", "calm", "sad", "angry", "tired":
		default:
			return invalidData("无效的心情")
		}
	}
	if name == "records" {
		styleID, _ := row["style_id"].(string)
		if _, err := uuid.Parse(styleID); err != nil {
			return invalidData("无效的打卡样式 ID")
		}
		completion, ok := row["task_completion"].(map[string]any)
		if !ok {
			return invalidData("task_completion 必须为对象")
		}
		for _, flag := range completion {
			if _, ok := flag.(bool); !ok {
				return invalidData("打卡完成状态必须为布尔值")
			}
		}
	}
	return nil
}

func validateRelations(ctx context.Context, tx *sql.Tx, module string) error {
	if module == "booklet" {
		return nil
	}
	rows, err := tx.QueryContext(ctx, `SELECT id,name,parent_id FROM essay_labels`)
	if err != nil {
		return err
	}
	labels := []model.EssayLabel{}
	for rows.Next() {
		var label model.EssayLabel
		if err := rows.Scan(&label.ID, &label.Name, &label.ParentID); err != nil {
			rows.Close()
			return err
		}
		labels = append(labels, label)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	if err := model.ValidateEssayLabels(labels); err != nil {
		return invalidData("%s", err.Error())
	}
	var invalid int
	if err := tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM essay_articles a,json_each(a.labels) l WHERE NOT EXISTS (SELECT 1 FROM essay_labels WHERE id=l.value)`).Scan(&invalid); err != nil {
		return err
	}
	if invalid > 0 {
		return invalidData("随笔引用了不存在的标签，请刷新后重试")
	}
	return nil
}

func refreshStats(ctx context.Context, tx *sql.Tx, module string) error {
	if module == "essay" {
		if _, err := tx.ExecContext(ctx, `
			WITH counts AS (
				SELECT j.value AS label_id, COUNT(DISTINCT a.id) AS n
				FROM essay_articles a CROSS JOIN json_each(a.labels) j
				GROUP BY j.value
			)
			UPDATE essay_labels AS label SET essay_count = COALESCE(counts.n, 0)
			FROM essay_labels AS current LEFT JOIN counts ON counts.label_id = current.id
			WHERE label.id = current.id AND label.essay_count IS NOT COALESCE(counts.n, 0)`); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, `DELETE FROM essay_year_summaries;
			INSERT INTO essay_year_summaries(year,essay_count,word_count,month_summaries)
			SELECT year,SUM(n),SUM(words),json_group_array(json_object('month',month,'essay_count',n,'word_count',words))
			FROM (SELECT substr(date,1,4) year,CAST(CAST(substr(date,6,2) AS INTEGER) AS TEXT) month,COUNT(*) n,SUM(word_count) words FROM essay_articles GROUP BY substr(date,1,7) ORDER BY date) GROUP BY year`)
		return err
	}
	rows, err := tx.QueryContext(ctx, `SELECT style_id,date,task_completion FROM booklet_records ORDER BY style_id,date`)
	if err != nil {
		return err
	}
	type stats struct {
		count, full, streak, fullStreak, longest, longestFull int
		last, lastFull                                        time.Time
	}
	byStyle := map[string]*stats{}
	for rows.Next() {
		var id, date, raw string
		if err := rows.Scan(&id, &date, &raw); err != nil {
			rows.Close()
			return err
		}
		s := byStyle[id]
		if s == nil {
			s = &stats{}
			byStyle[id] = s
		}
		d, _ := time.Parse("2006-01-02", date)
		s.count++
		if d.Sub(s.last) == 24*time.Hour {
			s.streak++
		} else {
			s.streak = 1
		}
		s.last = d
		s.longest = max(s.longest, s.streak)
		completion := map[string]bool{}
		if err := json.Unmarshal([]byte(raw), &completion); err != nil {
			rows.Close()
			return err
		}
		full := true
		for _, flag := range completion {
			full = full && flag
		}
		if full {
			s.full++
			if d.Sub(s.lastFull) == 24*time.Hour {
				s.fullStreak++
			} else {
				s.fullStreak = 1
			}
			s.lastFull = d
			s.longestFull = max(s.longestFull, s.fullStreak)
		}
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `UPDATE booklet_styles SET valid_check_in=0,fully_done=0,longest_streak=0,longest_fully_streak=0`); err != nil {
		return err
	}
	for id, s := range byStyle {
		if _, err := tx.ExecContext(ctx, `UPDATE booklet_styles SET valid_check_in=?,fully_done=?,longest_streak=?,longest_fully_streak=? WHERE id=?`, s.count, s.full, s.longest, s.longestFull, id); err != nil {
			return err
		}
	}
	return nil
}
