package data_repo

// 随笔合并提交后的落库回执校验，比对提交内容与标签在库中是否生效。

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"reflect"
	"slices"

	"github.com/google/uuid"

	"monarch/internal/dbutil"
	"monarch/internal/model"
)

// EssayReceipt 记录单条随笔在本次合并后正文等核心字段与标签列表是否按提交值落库生效。
type EssayReceipt struct {
	ID           uuid.UUID `json:"id"`
	ContentSaved bool      `json:"content_saved"`
	LabelsSaved  bool      `json:"labels_saved"`
}

func essayReceipts(ctx context.Context, tx *sql.Tx, essays []model.EssayArticle) ([]EssayReceipt, error) {
	if len(essays) == 0 {
		return []EssayReceipt{}, nil
	}
	ids := make([]uuid.UUID, len(essays))
	for i, essay := range essays {
		ids[i] = essay.ID
	}
	type savedRow struct {
		title, content string
		mood           *string
		images         []string
		labels         []string
		messages       []any
	}
	saved := make(map[uuid.UUID]savedRow, len(essays))
	rows, err := tx.QueryContext(ctx,
		`SELECT id, title, content, mood, imgs, labels, messages FROM essay_articles WHERE id IN (`+dbutil.Placeholders(len(ids))+`)`,
		dbutil.Args(ids)...)
	if err != nil {
		return nil, err
	}
	for rows.Next() {
		var id uuid.UUID
		var row savedRow
		var images, labels, messages []byte
		if err := rows.Scan(&id, &row.title, &row.content, &row.mood, &images, &labels, &messages); err != nil {
			rows.Close()
			return nil, err
		}
		if err := errors.Join(
			json.Unmarshal(images, &row.images),
			json.Unmarshal(labels, &row.labels),
			json.Unmarshal(messages, &row.messages),
		); err != nil {
			rows.Close()
			return nil, err
		}
		saved[id] = row
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return nil, err
	}
	rows.Close()

	receipts := make([]EssayReceipt, 0, len(essays))
	for _, essay := range essays {
		receipt := EssayReceipt{ID: essay.ID}
		row, ok := saved[essay.ID]
		if !ok {
			receipts = append(receipts, receipt)
			continue
		}
		var submittedMessages []any
		if err := json.Unmarshal(essayMessages(essay.Messages), &submittedMessages); err != nil {
			return nil, err
		}
		receipt.ContentSaved = row.title == essay.Title && row.content == essay.Content &&
			reflect.DeepEqual(row.mood, essay.Mood) && slices.Equal(row.images, essay.Imgs) &&
			slices.EqualFunc(row.messages, submittedMessages, reflect.DeepEqual)
		receipt.LabelsSaved = slices.Equal(row.labels, essay.Labels)
		receipts = append(receipts, receipt)
	}
	return receipts, nil
}

func essayMessages(messages json.RawMessage) json.RawMessage {
	if len(messages) == 0 {
		return json.RawMessage("[]")
	}
	return messages
}
