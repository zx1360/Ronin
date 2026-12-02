package db

// 增量列迁移与用户数据同步前置条件维护（移除破坏同步时间戳的触发器并确保隐藏根标签存在）。

import (
	"context"
	"database/sql"
	"fmt"
	"log"

	"monarch/internal/model"
)

type addedColumn struct {
	table string
	name  string
	ddl   string
}

// 加列时同步更新 sqlite.sql，为新库直接建表。
var addedColumns = []addedColumn{
	{table: "media_assets", name: "last_processed_request", ddl: "last_processed_request TEXT"},
	{table: "essay_articles", name: "title", ddl: "title TEXT NOT NULL DEFAULT ''"},
	{table: "essay_articles", name: "labels_updated_at", ddl: "labels_updated_at TEXT"},
	{table: "essay_labels", name: "parent_id", ddl: "parent_id TEXT"},
	// 任务与产物的输入档位、执行者指纹。
	{table: "jobs", name: "input_sig", ddl: "input_sig TEXT"},
	{table: "media_ai", name: "phash_input_sig", ddl: "phash_input_sig TEXT"},
	{table: "media_ai", name: "ocr_input_sig", ddl: "ocr_input_sig TEXT"},
	{table: "media_ai", name: "caption_input_sig", ddl: "caption_input_sig TEXT"},
	{table: "embeddings", name: "input_sig", ddl: "input_sig TEXT"},
	{table: "faces", name: "input_sig", ddl: "input_sig TEXT"},
}

func ensureColumns(ctx context.Context, tx *sql.Tx) error {
	existing, err := tableColumns(ctx, tx)
	if err != nil {
		return err
	}
	for _, column := range addedColumns {
		columns, ok := existing[column.table]
		if !ok || len(columns) == 0 || columns[column.name] {
			continue
		}
		stmt := fmt.Sprintf("ALTER TABLE %s ADD COLUMN %s", column.table, column.ddl)
		if _, err := tx.ExecContext(ctx, stmt); err != nil {
			return fmt.Errorf("补充列 %s.%s 失败: %w", column.table, column.name, err)
		}
		log.Printf("数据库迁移：%s 增加列 %s", column.table, column.name)
	}
	return nil
}

func ensureUserDataSync(ctx context.Context, tx *sql.Tx) error {
	// 同步时间戳由客户端写入；移除可能覆盖 updated_at 的触发器以免破坏合并顺序。
	for _, table := range []string{"essay_articles", "essay_labels", "essay_year_summaries", "booklet_styles", "booklet_records"} {
		if _, err := tx.ExecContext(ctx, "DROP TRIGGER IF EXISTS trg_"+table+"_updated_at"); err != nil {
			return err
		}
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO essay_labels(id,name)
		SELECT ?, ?
		WHERE NOT EXISTS (SELECT 1 FROM essay_labels WHERE id = ? OR (name = ? AND parent_id IS NULL))`,
		model.HiddenEssayLabelID, model.HiddenEssayLabelName, model.HiddenEssayLabelID, model.HiddenEssayLabelName); err != nil {
		return err
	}
	// 同步补齐隐藏根标签的变更记录，使增量拉取（after > 0）也能感知迁移新增的默认标签。
	_, err := tx.ExecContext(ctx, `INSERT INTO user_data_changes(module,collection,row_id,updated_at,deleted)
		SELECT 'essay', 'labels', id, updated_at, 0 FROM essay_labels
		WHERE id = ? AND NOT EXISTS (
			SELECT 1 FROM user_data_changes WHERE module = 'essay' AND collection = 'labels' AND row_id = ?
		)`,
		model.HiddenEssayLabelID, model.HiddenEssayLabelID)
	return err
}

// tableColumns 返回各表已有列名集合（只关心 addedColumns 涉及的列）。
func tableColumns(ctx context.Context, tx *sql.Tx) (map[string]map[string]bool, error) {
	tables := map[string]map[string]bool{}
	for _, column := range addedColumns {
		if _, ok := tables[column.table]; ok {
			continue
		}
		columns, err := columnsOf(ctx, tx, column.table)
		if err != nil {
			return nil, err
		}
		tables[column.table] = columns
	}
	return tables, nil
}

func columnsOf(ctx context.Context, tx *sql.Tx, table string) (map[string]bool, error) {
	rows, err := tx.QueryContext(ctx, "SELECT name FROM pragma_table_info(?)", table)
	if err != nil {
		return nil, fmt.Errorf("读取表结构失败 (%s): %w", table, err)
	}
	defer rows.Close()

	columns := map[string]bool{}
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err != nil {
			return nil, fmt.Errorf("扫描表结构失败 (%s): %w", table, err)
		}
		columns[name] = true
	}
	return columns, rows.Err()
}
