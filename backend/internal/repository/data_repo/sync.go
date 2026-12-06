package data_repo

// 随笔与打卡的增量拉取（ReadSync）和事务内逐行合并（MergeSync / MergeSyncWithReceipt）。

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/google/uuid"

	"monarch/internal/dbutil"
	"monarch/internal/galleryfs"
	"monarch/internal/model"
	"monarch/internal/service/db"
)

// SyncVersion 为当前用户数据增量合并协议版本号。
const SyncVersion = 2

// ErrInvalidSyncCursor 表示客户端传入的同步游标超前于服务端当前修订号。
var ErrInvalidSyncCursor = errors.New("同步游标已失效，请重新完整合并")

// ErrSyncConflict 表示带 base_cursor 前提的在线提交检测到并发更新而整批拒绝。
var ErrSyncConflict = errors.New("另一端已更新数据，本次修改未写入；请核对最新版本后重试")

// ErrInvalidData 表示同步负载未通过协议版本、字段格式或关联约束校验。
var ErrInvalidData = errors.New("同步数据校验失败")

func invalidData(format string, args ...any) error {
	return fmt.Errorf("%w: "+format, append([]any{ErrInvalidData}, args...)...)
}

// Tombstone 表示单条记录的持久化删除标记。
type Tombstone struct {
	Collection string         `json:"collection"`
	ID         string         `json:"id"`
	UpdatedAt  model.FlexTime `json:"updated_at"`
}

// SyncData 封装客户端提交的增量同步批次（每次请求仅作用于 essay 或 booklet 单模块）。
type SyncData struct {
	SyncVersion        int                   `json:"sync_version"`
	BaseCursor         *int64                `json:"base_cursor,omitempty"`
	EssaySchemaVersion int                   `json:"essay_schema_version,omitempty"`
	Essays             []model.EssayArticle  `json:"essays,omitempty"`
	Labels             []model.EssayLabel    `json:"labels,omitempty"`
	Styles             []model.BookletStyle  `json:"styles,omitempty"`
	Records            []model.BookletRecord `json:"records,omitempty"`
	Tombstones         []Tombstone           `json:"tombstones,omitempty"`
}

type collection struct {
	name, table, columns string
	jsonColumns          string
}

var collections = map[string][]collection{
	"essay": {
		{"labels", "essay_labels", "id,name,essay_count,parent_id,created_at,updated_at", ""},
		{"essays", "essay_articles", "id,date,word_count,content,title,imgs,labels,messages,mood,created_at,updated_at,labels_updated_at", ",imgs,labels,messages,"},
	},
	"booklet": {
		{"styles", "booklet_styles", "id,start_date,valid_check_in,fully_done,longest_streak,longest_fully_streak,tasks,created_at,updated_at", ",tasks,"},
		{"records", "booklet_records", "id,style_id,date,message,task_completion,mood,created_at,updated_at", ",task_completion,"},
	},
}

func findCollection(module, name string) (collection, error) {
	for _, spec := range collections[module] {
		if spec.name == name {
			return spec, nil
		}
	}
	return collection{}, fmt.Errorf("无效的数据集合: %s/%s", module, name)
}

// ReadSync 在同一读快照中取游标、行和 tombstone，避免分页边界漏掉并发写入。
func ReadSync(module string, after int64) (map[string]any, error) {
	ctx, cancel := db.GetLongCtx()
	defer cancel()
	tx, err := db.Read().BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	var cursor int64
	if err := tx.QueryRowContext(ctx, `SELECT COALESCE(MAX(revision),0) FROM user_data_changes WHERE module=?`, module).Scan(&cursor); err != nil {
		return nil, err
	}
	if after > cursor {
		return nil, ErrInvalidSyncCursor
	}
	result := map[string]any{"sync_version": SyncVersion, "cursor": cursor, "tombstones": []Tombstone{}}
	for _, spec := range collections[module] {
		columns := strings.Split(spec.columns, ",")
		query := "SELECT r." + strings.Join(columns, ",r.") + " FROM " + spec.table + " r"
		args := []any{}
		if after > 0 {
			query += ` JOIN user_data_changes c ON c.module=? AND c.collection=? AND c.row_id=r.id WHERE c.revision>? AND c.deleted=0`
			args = []any{module, spec.name, after}
		}
		rows, err := tx.QueryContext(ctx, query+" ORDER BY r.id", args...)
		if err != nil {
			return nil, err
		}
		items := []map[string]any{}
		for rows.Next() {
			values, ptrs := make([]any, len(columns)), make([]any, len(columns))
			for i := range values {
				ptrs[i] = &values[i]
			}
			if err := rows.Scan(ptrs...); err != nil {
				rows.Close()
				return nil, err
			}
			item := map[string]any{}
			for i, column := range columns {
				value := values[i]
				if raw, ok := value.([]byte); ok {
					value = string(raw)
				}
				if raw, ok := value.(string); ok {
					switch {
					case strings.Contains(spec.jsonColumns, ","+column+","):
						value = json.RawMessage(raw)
					case column == "created_at" || column == "updated_at" || column == "labels_updated_at" || (column == "date" && module == "essay"):
						value = model.FlexTime(dbutil.Time(raw))
					case column == "start_date":
						value = dbutil.Time(raw).UTC().Format("2006-01-02")
					}
				}
				item[column] = value
			}
			if spec.name == "essays" && item["labels_updated_at"] == nil {
				item["labels_updated_at"] = item["updated_at"]
			}
			items = append(items, item)
		}
		if err := rows.Err(); err != nil {
			rows.Close()
			return nil, err
		}
		rows.Close()
		result[spec.name] = items
	}
	rows, err := tx.QueryContext(ctx, `SELECT collection,row_id,updated_at FROM user_data_changes WHERE module=? AND deleted=1 AND revision>? ORDER BY revision`, module, after)
	if err != nil {
		return nil, err
	}
	deleted := []Tombstone{}
	for rows.Next() {
		var item Tombstone
		if err := rows.Scan(&item.Collection, &item.ID, &item.UpdatedAt); err != nil {
			rows.Close()
			return nil, err
		}
		deleted = append(deleted, item)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	result["tombstones"] = deleted
	if module == "essay" {
		result["essay_schema_version"] = model.EssaySchemaVersion
		summaries := []model.EssayYearSummary{}
		rows, err := tx.QueryContext(ctx, `SELECT year,essay_count,word_count,month_summaries,updated_at FROM essay_year_summaries ORDER BY year DESC`)
		if err != nil {
			return nil, err
		}
		for rows.Next() {
			var summary model.EssayYearSummary
			var monthly []byte
			if err := rows.Scan(&summary.Year, &summary.EssayCount, &summary.WordCount, &monthly, &summary.UpdatedAt); err != nil {
				rows.Close()
				return nil, err
			}
			summary.MonthSummaries = json.RawMessage(monthly)
			summaries = append(summaries, summary)
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return nil, err
		}
		result["year_summaries"] = summaries
	}
	return result, tx.Commit()
}

// Images 同时校验路径；合并时不清理未引用文件，离线端仍可能引用它们。
func (data SyncData) Images(module string) (map[string]bool, error) {
	refs := map[string]bool{}
	add := func(path string) error {
		if path == "" {
			return nil
		}
		path = strings.TrimPrefix(path, "/")
		prefix := "img_storage/" + module + "/"
		name := strings.TrimPrefix(path, prefix)
		if strings.Contains(path, "\\") || !strings.HasPrefix(path, prefix) || !galleryfs.IsSafeFileName(name) {
			return fmt.Errorf("图片路径不在模块目录内: %s", path)
		}
		refs[name] = true
		return nil
	}
	for _, essay := range data.Essays {
		for _, image := range essay.Imgs {
			if err := add(image); err != nil {
				return nil, err
			}
		}
	}
	for _, style := range data.Styles {
		var tasks []struct {
			Image string `json:"image"`
		}
		if err := json.Unmarshal(style.Tasks, &tasks); err != nil {
			return nil, fmt.Errorf("无效的打卡任务: %w", err)
		}
		for _, task := range tasks {
			if err := add(task.Image); err != nil {
				return nil, err
			}
		}
	}
	return refs, nil
}

// MergeSync 在单事务内校验并按逐行时间戳合并同步批次（不返回随笔落库回执）。
func MergeSync(module string, data SyncData) error {
	return MergeSyncWithReceipt(module, data, nil)
}

// MergeSyncWithReceipt 在单事务内校验并合并同步批次、刷新衍生统计；
// 若传入 BaseCursor 则先做乐观锁快照比对，receipt 非 nil 时额外返回随笔落库回执。
func MergeSyncWithReceipt(module string, data SyncData, receipt *[]EssayReceipt) error {
	if data.SyncVersion != SyncVersion {
		return invalidData("请更新客户端：用户数据需要 sync_version=%d 的增量合并协议", SyncVersion)
	}
	if _, ok := collections[module]; !ok {
		return invalidData("不支持的模块: %s", module)
	}
	if (module == "essay" && (len(data.Styles)+len(data.Records) > 0)) || (module == "booklet" && (len(data.Essays)+len(data.Labels) > 0)) {
		return invalidData("提交的数据不属于当前模块")
	}
	ctx, cancel := db.GetLongCtx()
	defer cancel()
	return db.Tx(ctx, func(tx *sql.Tx) error {
		// BaseCursor 校验依赖 _txlock=immediate 在读游标前取得写锁，防止其他事务在校验与落库之间提交。
		if data.BaseCursor != nil {
			var current int64
			if err := tx.QueryRowContext(ctx, `SELECT COALESCE(MAX(revision),0) FROM user_data_changes WHERE module=?`, module).Scan(&current); err != nil {
				return err
			}
			if *data.BaseCursor < 0 || *data.BaseCursor != current {
				return ErrSyncConflict
			}
		}
		changed := false
		seen := map[string]bool{}
		for _, item := range data.Tombstones {
			if err := validVersion(item.ID, item.UpdatedAt); err != nil {
				return err
			}
			item.ID = uuid.MustParse(item.ID).String()
			spec, err := findCollection(module, item.Collection)
			if err != nil {
				return err
			}
			key := "delete:" + item.Collection + ":" + item.ID
			if seen[key] {
				return invalidData("数据 ID 重复: %s", key)
			}
			seen[key] = true
			updated, err := deleteRow(ctx, tx, module, spec, item.ID, dbutil.TS(item.UpdatedAt.Time()))
			if err != nil {
				return err
			}
			changed = changed || updated
		}
		// 借助 JSON 标签和自定义编码将类型化切片转为 []map[string]any，复用行校验和按列写入。
		// 转换失败时，同一事务内已应用的删除标记和行也会回滚。
		merge := func(name string, value any) error {
			raw, err := json.Marshal(value)
			if err != nil {
				return err
			}
			var items []map[string]any
			if err := json.Unmarshal(raw, &items); err != nil {
				return err
			}
			spec, _ := findCollection(module, name)
			for _, row := range items {
				id, _ := row["id"].(string)
				key := "row:" + name + ":" + id
				if seen[key] {
					return invalidData("数据 ID 重复: %s", key)
				}
				seen[key] = true
				updated, err := mergeRow(ctx, tx, module, spec, row, data.EssaySchemaVersion >= model.EssaySchemaVersion)
				if err != nil {
					return err
				}
				changed = changed || updated
			}
			return nil
		}
		if module == "essay" {
			if err := merge("labels", data.Labels); err != nil {
				return err
			}
			if err := merge("essays", data.Essays); err != nil {
				return err
			}
		} else {
			if err := merge("styles", data.Styles); err != nil {
				return err
			}
			if err := merge("records", data.Records); err != nil {
				return err
			}
		}
		if err := validateRelations(ctx, tx, module); err != nil {
			return err
		}
		if changed {
			if err := refreshStats(ctx, tx, module); err != nil {
				return err
			}
		}
		if receipt != nil {
			confirmed, err := essayReceipts(ctx, tx, data.Essays)
			if err != nil {
				return err
			}
			*receipt = confirmed
		}
		return nil
	})
}

func validVersion(id string, updated model.FlexTime) error {
	parsed, err := uuid.Parse(id)
	if err != nil || parsed == uuid.Nil || updated.Time().IsZero() {
		return invalidData("数据缺少有效的 id 或 updated_at")
	}
	if updated.Time().After(time.Now().Add(5 * time.Minute)) {
		return invalidData("updated_at 超前超过五分钟，请校准设备时间")
	}
	return nil
}

func rowVersion(ctx context.Context, tx *sql.Tx, module string, spec collection, id string) (string, bool, error) {
	var stamp string
	var deleted bool
	err := tx.QueryRowContext(ctx, `SELECT updated_at,deleted FROM user_data_changes WHERE module=? AND collection=? AND row_id=?`, module, spec.name, id).Scan(&stamp, &deleted)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return "", false, err
	}
	var current string
	err = tx.QueryRowContext(ctx, "SELECT updated_at FROM "+spec.table+" WHERE id=?", id).Scan(&current)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return "", false, err
	}
	if current > stamp {
		return current, false, nil
	}
	return stamp, deleted, nil
}

func trackChange(ctx context.Context, tx *sql.Tx, module string, spec collection, id, stamp string, deleted bool) error {
	_, err := tx.ExecContext(ctx, `INSERT OR REPLACE INTO user_data_changes(module,collection,row_id,updated_at,deleted) VALUES(?,?,?,?,?)`, module, spec.name, id, stamp, deleted)
	return err
}

func deleteRow(ctx context.Context, tx *sql.Tx, module string, spec collection, id, stamp string) (bool, error) {
	current, deleted, err := rowVersion(ctx, tx, module, spec, id)
	if err != nil || current > stamp || (current == stamp && deleted) {
		return false, err
	}
	if spec.name == "labels" {
		var name string
		var parent *string
		_ = tx.QueryRowContext(ctx, `SELECT name,parent_id FROM essay_labels WHERE id=?`, id).Scan(&name, &parent)
		if id == model.HiddenEssayLabelID || (name == model.HiddenEssayLabelName && parent == nil) {
			return false, invalidData("隐藏标签不可删除")
		}
	}
	if spec.name == "styles" {
		rows, err := tx.QueryContext(ctx, `SELECT id,updated_at FROM booklet_records WHERE style_id=?`, id)
		if err != nil {
			return false, err
		}
		ids := []string{}
		for rows.Next() {
			var child, updated string
			if err := rows.Scan(&child, &updated); err != nil {
				rows.Close()
				return false, err
			}
			if updated > stamp {
				rows.Close()
				return false, invalidData("样式存在更新的打卡记录，请刷新后再删除")
			}
			ids = append(ids, child)
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return false, err
		}
		records, _ := findCollection(module, "records")
		for _, child := range ids {
			if _, err := deleteRow(ctx, tx, module, records, child, stamp); err != nil {
				return false, err
			}
		}
	}
	if _, err := tx.ExecContext(ctx, "DELETE FROM "+spec.table+" WHERE id=?", id); err != nil {
		return false, err
	}
	return true, trackChange(ctx, tx, module, spec, id, stamp, true)
}

func mergeRow(ctx context.Context, tx *sql.Tx, module string, spec collection, row map[string]any, splitLabels bool) (bool, error) {
	id, _ := row["id"].(string)
	updatedRaw, _ := row["updated_at"].(string)
	updatedAt, err := dbutil.ParseTS(updatedRaw)
	if err != nil {
		return false, invalidData("无效的 updated_at")
	}
	updated := model.FlexTime(updatedAt)
	if err := validVersion(id, updated); err != nil {
		return false, err
	}
	stamp := dbutil.TS(updated.Time())
	current, deleted, err := rowVersion(ctx, tx, module, spec, id)
	if err != nil {
		return false, err
	}
	changeContent := stamp > current
	var labelStamp string
	changeLabels := false
	// v3 用 updated_at 合并正文，显式 labels_updated_at 可独立推进现有记录的标签，缺省时沿用正文版本。
	// v2 用 updated_at 推进标签。现有记录还要求正文获胜、标签有变化且附带的标签版本未落后。
	if spec.name == "essays" && (changeContent || (splitLabels && !deleted && row["labels_updated_at"] != nil)) {
		labelStamp = stamp
		var observed string
		if raw, ok := row["labels_updated_at"].(string); ok {
			parsed, err := dbutil.ParseTS(raw)
			if err != nil {
				return false, err
			}
			if err := validVersion(id, model.FlexTime(parsed)); err != nil {
				return false, err
			}
			observed = dbutil.TS(parsed)
			if splitLabels {
				labelStamp = observed
			}
		}
		changeLabels = true
		if current != "" && !deleted {
			var previous, labels string
			if err := tx.QueryRowContext(ctx, `SELECT COALESCE(labels_updated_at, updated_at), json(labels) FROM essay_articles WHERE id=?`, id).Scan(&previous, &labels); err != nil {
				return false, err
			}
			changeLabels = labelStamp > previous
			if changeLabels && !splitLabels {
				incoming, _ := json.Marshal(row["labels"])
				changeLabels = (observed == "" || observed >= previous) && string(incoming) != labels
			}
		}
	}
	if !changeContent && !changeLabels {
		return false, nil
	}
	if err := validateRow(spec.name, row); err != nil {
		return false, err
	}
	if spec.name == "records" {
		styleID, _ := row["style_id"].(string)
		styles, _ := findCollection(module, "styles")
		parent, deleted, err := rowVersion(ctx, tx, module, styles, styleID)
		if err != nil {
			return false, err
		}
		if deleted && parent >= stamp {
			if _, err := tx.ExecContext(ctx, `DELETE FROM booklet_records WHERE id=?`, id); err != nil {
				return false, err
			}
			return true, trackChange(ctx, tx, module, spec, id, parent, true)
		}
		var tasksRaw string
		if err := tx.QueryRowContext(ctx, `SELECT tasks FROM booklet_styles WHERE id=?`, styleID).Scan(&tasksRaw); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return false, invalidData("打卡样式不存在，请刷新后重试")
			}
			return false, err
		}
		var tasks []struct {
			ID string `json:"id"`
		}
		if err := json.Unmarshal([]byte(tasksRaw), &tasks); err != nil {
			return false, err
		}
		completion, _ := row["task_completion"].(map[string]any)
		if len(completion) != len(tasks) {
			return false, invalidData("打卡任务与样式不一致")
		}
		for _, task := range tasks {
			if _, ok := completion[task.ID]; !ok {
				return false, invalidData("打卡任务与样式不一致")
			}
		}
		// validateRow 已确认 date 是合法日期字符串，可安全取前 10 字节作为日历日。
		dateText, _ := row["date"].(string)
		var other, otherStamp string
		err = tx.QueryRowContext(ctx, `SELECT id,updated_at FROM booklet_records WHERE style_id=? AND date=? AND id<>?`, styleID, dateText[:10], id).Scan(&other, &otherStamp)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return false, err
		}
		if other != "" {
			if otherStamp >= stamp {
				if _, err := tx.ExecContext(ctx, `DELETE FROM booklet_records WHERE id=?`, id); err != nil {
					return false, err
				}
				return true, trackChange(ctx, tx, module, spec, id, otherStamp, true)
			}
			if _, err := deleteRow(ctx, tx, module, spec, other, stamp); err != nil {
				return false, err
			}
		}
	}
	columns := strings.Split(spec.columns, ",")
	// created_at 和随笔 date 只在插入时写入，冲突更新保留原始创建时间与归档日期。
	values, assignments := []any{}, []string{}
	for _, column := range columns {
		value := row[column]
		switch {
		case strings.Contains(spec.jsonColumns, ","+column+","):
			if value == nil {
				if column == "task_completion" {
					value = map[string]bool{}
				} else {
					value = []any{}
				}
			}
			raw, _ := json.Marshal(value)
			value = string(raw)
		case column == "updated_at":
			value = stamp
		case column == "labels_updated_at":
			value = labelStamp
		case column == "created_at":
			value = stamp
			if text, ok := row[column].(string); ok {
				if parsed, err := dbutil.ParseTS(text); err == nil {
					value = dbutil.TS(parsed)
				}
			}
		case column == "start_date":
			value = dbutil.TS(dbutil.Date(row[column].(string)[:10]))
		case column == "date":
			text := row[column].(string)
			if module == "booklet" {
				value = text[:10]
			} else {
				parsed, _ := dbutil.ParseTS(text)
				value = dbutil.TS(parsed)
			}
		}
		values = append(values, value)
		if spec.name == "essays" && (column == "labels" || column == "labels_updated_at") {
			if changeLabels {
				assignments = append(assignments, column+"=excluded."+column)
			} else if column == "labels_updated_at" {
				assignments = append(assignments, "labels_updated_at=COALESCE(essay_articles.labels_updated_at,essay_articles.updated_at)")
			}
		} else if changeContent && column != "id" && column != "created_at" && !(spec.name == "essays" && column == "date") {
			assignments = append(assignments, column+"=excluded."+column)
		}
	}
	_, err = tx.ExecContext(ctx, "INSERT INTO "+spec.table+" ("+spec.columns+") VALUES ("+dbutil.Placeholders(len(columns))+") ON CONFLICT(id) DO UPDATE SET "+strings.Join(assignments, ","), values...)
	if err != nil {
		return false, err
	}
	return true, trackChange(ctx, tx, module, spec, id, max(current, stamp), false)
}
