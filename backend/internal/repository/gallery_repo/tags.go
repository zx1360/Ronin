package gallery_repo

// 画廊层级标签树的查询、子孙展开、增删改查与 full_path 维护。

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"

	"github.com/google/uuid"

	"monarch/internal/model"
	"monarch/internal/service/db"
)

// 画廊标签与媒体变更的业务哨兵错误，由上层映射为对应 HTTP 状态码。
var (
	ErrTagNotFound         = errors.New("标签不存在")
	ErrTagNameConflict     = errors.New("同级已存在同名标签")
	ErrTagIDConflict       = errors.New("标签 ID 已存在且内容不一致")
	ErrTagParentNotFound   = errors.New("父标签不存在")
	ErrTagCycle            = errors.New("不能将标签移动到其子孙节点下")
	ErrTagEmptyName        = errors.New("标签名不能为空")
	ErrMediaNotFound       = errors.New("媒体不存在")
	ErrMediaSelfGroup      = errors.New("媒体不能捆绑到自身")
	ErrMediaGroupLead      = errors.New("主文件必须为未删除的独立媒体")
	ErrMediaGroupSelection = errors.New("此次操作涉及未选中的组员，请先在相册中检查该捆绑组")
	ErrMediaKept           = errors.New("选中的文件中有已保留项目，请先恢复其推荐资格")
)

// TagPatch 描述标签更新补丁；MoveToRoot 为 true 时移至根级，非 nil 字段才会更新。
type TagPatch struct {
	Name       *string
	ParentID   *uuid.UUID
	MoveToRoot bool
	IsFavorite *bool
}

// FetchAllTags 按 full_path 升序读取全部标签，并统计每个标签下未删除媒体的关联数。
func FetchAllTags() ([]model.Tag, error) {
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	rows, err := db.Read().QueryContext(ctx, `
		SELECT t.id, t.created_at, t.updated_at, t.name, t.parent_id, t.full_path, t.is_favorite,
			COUNT(m.id) AS media_count
		FROM tags t
		LEFT JOIN media_tag_links l ON l.tag_id = t.id
		LEFT JOIN media_assets m ON m.id = l.media_id AND m.is_deleted = 0
		GROUP BY t.id
		ORDER BY t.full_path ASC
	`)
	if err != nil {
		return nil, fmt.Errorf("查询标签失败: %w", err)
	}
	defer rows.Close()

	tags := []model.Tag{}
	for rows.Next() {
		var tag model.Tag
		if err := rows.Scan(
			&tag.ID, &tag.CreatedAt, &tag.UpdatedAt, &tag.Name,
			&tag.ParentID, &tag.FullPath, &tag.IsFavorite, &tag.MediaCount,
		); err != nil {
			return nil, fmt.Errorf("扫描标签行失败: %w", err)
		}
		tags = append(tags, tag)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历标签结果集失败: %w", err)
	}
	return tags, nil
}

// FetchMediaTagLinks 批量查询指定媒体 ID 集合的标签关联记录。
func FetchMediaTagLinks(mediaIDs []uuid.UUID) ([]model.MediaTagLink, error) {
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()
	return fetchMediaTagLinks(ctx, mediaIDs)
}

func fetchMediaTagLinks(ctx context.Context, mediaIDs []uuid.UUID) ([]model.MediaTagLink, error) {
	if len(mediaIDs) == 0 {
		return []model.MediaTagLink{}, nil
	}
	clause, args := inClause(mediaIDs)
	rows, err := db.Read().QueryContext(ctx,
		`SELECT media_id, tag_id FROM media_tag_links WHERE media_id `+clause, args...)
	if err != nil {
		return nil, fmt.Errorf("查询媒体标签关联失败: %w", err)
	}
	defer rows.Close()

	links := []model.MediaTagLink{}
	for rows.Next() {
		var link model.MediaTagLink
		if err := rows.Scan(&link.MediaID, &link.TagID); err != nil {
			return nil, fmt.Errorf("扫描标签关联行失败: %w", err)
		}
		links = append(links, link)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("遍历标签关联结果集失败: %w", err)
	}
	return links, nil
}

// FetchTagByID 按 ID 读取单个标签（不含 media_count）；不存在时返回 (nil, nil)。
func FetchTagByID(id uuid.UUID) (*model.Tag, error) {
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	var tag model.Tag
	err := db.Read().QueryRowContext(ctx, `
		SELECT id, created_at, updated_at, name, parent_id, full_path, is_favorite
		FROM tags WHERE id = ?`, id).Scan(
		&tag.ID, &tag.CreatedAt, &tag.UpdatedAt, &tag.Name,
		&tag.ParentID, &tag.FullPath, &tag.IsFavorite,
	)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, nil
		}
		return nil, fmt.Errorf("查询标签失败: %w", err)
	}
	return &tag, nil
}

func descendantIDs(ctx context.Context, q interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
}, rootID uuid.UUID) ([]uuid.UUID, error) {
	rows, err := q.QueryContext(ctx, `
		WITH RECURSIVE sub AS (
			SELECT id FROM tags WHERE parent_id = ?
			UNION ALL
			SELECT t.id FROM tags t JOIN sub ON t.parent_id = sub.id
		) SELECT id FROM sub`, rootID)
	if err != nil {
		return nil, fmt.Errorf("查询子孙标签失败: %w", err)
	}
	defer rows.Close()

	ids := []uuid.UUID{}
	for rows.Next() {
		var childID uuid.UUID
		if err := rows.Scan(&childID); err != nil {
			return nil, fmt.Errorf("扫描子孙标签失败: %w", err)
		}
		ids = append(ids, childID)
	}
	return ids, rows.Err()
}

// ExpandTagIDs 预先在 Go 侧展开自身及全部子孙标签，避免相关子查询逐行递归。
func ExpandTagIDs(ids []uuid.UUID) ([]uuid.UUID, error) {
	if len(ids) == 0 {
		return nil, nil
	}
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	clause, args := inClause(ids)
	rows, err := db.Read().QueryContext(ctx, `
		WITH RECURSIVE sub(id) AS (
			SELECT id FROM tags WHERE id `+clause+`
			UNION
			SELECT t.id FROM tags t JOIN sub ON t.parent_id = sub.id
		) SELECT id FROM sub`, args...)
	if err != nil {
		return nil, fmt.Errorf("展开子孙标签失败: %w", err)
	}
	defer rows.Close()

	expanded := []uuid.UUID{}
	for rows.Next() {
		var id uuid.UUID
		if err := rows.Scan(&id); err != nil {
			return nil, fmt.Errorf("扫描子孙标签失败: %w", err)
		}
		expanded = append(expanded, id)
	}
	return expanded, rows.Err()
}

func rebuildTagPaths(ctx context.Context, tx *sql.Tx) error {
	type tagRow struct {
		id       uuid.UUID
		name     string
		parentID *uuid.UUID
		fullPath string
	}
	rows, err := tx.QueryContext(ctx, `SELECT id, name, parent_id, COALESCE(full_path, '') FROM tags`)
	if err != nil {
		return fmt.Errorf("读取标签树失败: %w", err)
	}
	nodes := map[uuid.UUID]*tagRow{}
	var order []uuid.UUID
	for rows.Next() {
		node := &tagRow{}
		if err := rows.Scan(&node.id, &node.name, &node.parentID, &node.fullPath); err != nil {
			rows.Close()
			return fmt.Errorf("扫描标签行失败: %w", err)
		}
		nodes[node.id] = node
		order = append(order, node.id)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return fmt.Errorf("遍历标签树失败: %w", err)
	}

	computed := make(map[uuid.UUID]string, len(nodes))
	var path func(id uuid.UUID, seen map[uuid.UUID]bool) string
	path = func(id uuid.UUID, seen map[uuid.UUID]bool) string {
		if value, ok := computed[id]; ok {
			return value
		}
		node := nodes[id]
		if node == nil || seen[id] {
			return ""
		}
		seen[id] = true
		value := node.name
		if node.parentID != nil {
			if parentPath := path(*node.parentID, seen); parentPath != "" {
				value = parentPath + "/" + node.name
			}
		}
		computed[id] = value
		return value
	}

	for _, id := range order {
		newPath := path(id, map[uuid.UUID]bool{})
		if nodes[id].fullPath == newPath {
			continue
		}
		if _, err := tx.ExecContext(ctx, `UPDATE tags SET full_path = ? WHERE id = ?`, newPath, id); err != nil {
			return fmt.Errorf("更新标签路径失败: %w", err)
		}
	}
	return nil
}

// CreateTag 生成新 UUID 创建标签，并同事务校验同级唯一性与重建 full_path。
func CreateTag(name string, parentID *uuid.UUID) (*model.Tag, error) {
	return CreateTagWithID(uuid.New(), name, parentID)
}

// CreateTagWithID 按指定 ID 创建标签；若 ID 已存在且名称和父节点完全一致则幂等返回，内容不同返回 ErrTagIDConflict。
func CreateTagWithID(id uuid.UUID, name string, parentID *uuid.UUID) (*model.Tag, error) {
	name = strings.TrimSpace(name)
	if name == "" {
		return nil, ErrTagEmptyName
	}
	if id == uuid.Nil {
		return nil, ErrTagIDConflict
	}

	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	err := db.Tx(ctx, func(tx *sql.Tx) error {
		var existingName string
		var existingParent *uuid.UUID
		err := tx.QueryRowContext(ctx, `SELECT name, parent_id FROM tags WHERE id = ?`, id).
			Scan(&existingName, &existingParent)
		if err == nil {
			if existingName == name && ((existingParent == nil && parentID == nil) ||
				(existingParent != nil && parentID != nil && *existingParent == *parentID)) {
				return nil
			}
			return ErrTagIDConflict
		}
		if !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		if err := ensureParentExist(ctx, tx, parentID); err != nil {
			return err
		}
		if err := ensureSiblingNameFree(ctx, tx, name, parentID, nil); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx,
			`INSERT INTO tags (id, name, parent_id) VALUES (?, ?, ?)`,
			id, name, parentID); err != nil {
			return classifyTagWriteError(err)
		}
		return rebuildTagPaths(ctx, tx)
	})
	if err != nil {
		return nil, err
	}
	return FetchTagByID(id)
}

// UpdateTag 更新标签名称、父节点或收藏状态，校验防环与同级唯一性并级联重建 full_path。
func UpdateTag(id uuid.UUID, patch TagPatch) (*model.Tag, error) {
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	err := db.Tx(ctx, func(tx *sql.Tx) error {
		var currentName string
		var currentParent *uuid.UUID
		err := tx.QueryRowContext(ctx,
			`SELECT name, parent_id FROM tags WHERE id = ?`, id).
			Scan(&currentName, &currentParent)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return ErrTagNotFound
			}
			return fmt.Errorf("查询标签失败: %w", err)
		}

		var b setBuilder
		effectiveName := currentName
		if patch.Name != nil {
			effectiveName = strings.TrimSpace(*patch.Name)
			if effectiveName == "" {
				return ErrTagEmptyName
			}
			b.add("name = ?", effectiveName)
		}

		effectiveParent := currentParent
		if patch.MoveToRoot || patch.ParentID != nil {
			effectiveParent = nil
			if patch.ParentID != nil {
				if *patch.ParentID == id {
					return ErrTagCycle
				}
				descendants, err := descendantIDs(ctx, tx, id)
				if err != nil {
					return err
				}
				for _, descendant := range descendants {
					if descendant == *patch.ParentID {
						return ErrTagCycle
					}
				}
				effectiveParent = patch.ParentID
			}
			if err := ensureParentExist(ctx, tx, effectiveParent); err != nil {
				return err
			}
			b.add("parent_id = ?", effectiveParent)
		}

		// SQLite 唯一索引不把 NULL 视为相等，显式校验同级重名。
		if patch.Name != nil || patch.MoveToRoot || patch.ParentID != nil {
			if err := ensureSiblingNameFree(ctx, tx, effectiveName, effectiveParent, &id); err != nil {
				return err
			}
		}

		if patch.IsFavorite != nil {
			b.add("is_favorite = ?", *patch.IsFavorite)
		}

		if !b.isEmpty() {
			query, args := b.build("tags", "id = ?", id)
			if _, err := tx.ExecContext(ctx, query, args...); err != nil {
				return classifyTagWriteError(err)
			}
			if err := rebuildTagPaths(ctx, tx); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return FetchTagByID(id)
}

// DeleteTag 删除指定标签（由外键级联清理子孙标签与媒体关联），返回含自身在内的全部已删标签 ID。
func DeleteTag(id uuid.UUID) ([]uuid.UUID, error) {
	ctx, cancel := db.GetDefaultCtx()
	defer cancel()

	var deleted []uuid.UUID
	err := db.Tx(ctx, func(tx *sql.Tx) error {
		var exists bool
		if err := tx.QueryRowContext(ctx,
			`SELECT EXISTS(SELECT 1 FROM tags WHERE id = ?)`, id).Scan(&exists); err != nil {
			return fmt.Errorf("查询标签失败: %w", err)
		}
		if !exists {
			return ErrTagNotFound
		}

		descendants, err := descendantIDs(ctx, tx, id)
		if err != nil {
			return err
		}
		deleted = append(descendants, id)

		if _, err := tx.ExecContext(ctx, `DELETE FROM tags WHERE id = ?`, id); err != nil {
			return fmt.Errorf("删除标签失败: %w", err)
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return deleted, nil
}

func classifyTagWriteError(err error) error {
	msg := err.Error()
	switch {
	case strings.Contains(msg, "UNIQUE constraint failed"):
		return ErrTagNameConflict
	case strings.Contains(msg, "FOREIGN KEY constraint failed"):
		return ErrTagParentNotFound
	}
	return fmt.Errorf("写入标签失败: %w", err)
}

func ensureParentExist(ctx context.Context, q rowQuerier, parentID *uuid.UUID) error {
	if parentID == nil {
		return nil
	}
	var exists bool
	if err := q.QueryRowContext(ctx,
		`SELECT EXISTS(SELECT 1 FROM tags WHERE id = ?)`, *parentID).Scan(&exists); err != nil {
		return fmt.Errorf("校验父标签失败: %w", err)
	}
	if !exists {
		return ErrTagParentNotFound
	}
	return nil
}

func ensureSiblingNameFree(ctx context.Context, q rowQuerier, name string, parentID, excludeID *uuid.UUID) error {
	var exists bool
	err := q.QueryRowContext(ctx, `
		SELECT EXISTS(
			SELECT 1 FROM tags
			WHERE name = ?
				AND parent_id IS ?
				AND (? IS NULL OR id <> ?)
		)`, name, parentID, excludeID, excludeID).Scan(&exists)
	if err != nil {
		return fmt.Errorf("校验同级同名失败: %w", err)
	}
	if exists {
		return ErrTagNameConflict
	}
	return nil
}
