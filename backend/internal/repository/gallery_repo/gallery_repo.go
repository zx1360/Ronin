// Package gallery_repo 提供画廊媒体资产、标签树、标注变更及主库标识的数据访问。
package gallery_repo

import (
	"context"
	"database/sql"
	"errors"
	"strings"

	"github.com/google/uuid"

	"monarch/internal/dbutil"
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

	// ErrProcessedRequestMismatch 同一 request_id 被复用到不同的媒体批次时返回。
	ErrProcessedRequestMismatch = errors.New("标记已处理的请求编号已用于另一批媒体")
)

type querier interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
	QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
}

// 较大的 ID 集合用一个 JSON 参数，避免拆开查询排序、递归展开或写入触发器时间。
func inClause(ids []uuid.UUID) (string, []any) {
	if len(ids) <= dbutil.QueryChunk {
		return "IN (" + dbutil.Placeholders(len(ids)) + ")", dbutil.Args(ids)
	}
	var list strings.Builder
	list.WriteByte('[')
	for i, id := range ids {
		if i > 0 {
			list.WriteByte(',')
		}
		list.WriteByte('"')
		list.WriteString(id.String())
		list.WriteByte('"')
	}
	list.WriteByte(']')
	return "IN (SELECT value FROM json_each(?))", []any{list.String()}
}
