package ai_handler

// 处理人脸人物分组的查询、命名、删除、合并、人工指派与重聚类；
// 涉及人物/人脸归属变更的操作均由引擎聚类锁串行化并失效内存缓存。

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/google/uuid"

	"monarch/internal/repository/ai_repo"
)

// ListPersons 返回全部人物分组及其人脸计数。
func ListPersons(c *gin.Context) {
	if !schemaGuard(c) {
		return
	}
	persons, err := ai_repo.ListPersons()
	if err != nil {
		fail(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"persons": persons, "total": len(persons)})
}

// ListPersonFaces 分页返回指定人物关联的人脸记录（limit 默认 100，上限 500）。
func ListPersonFaces(c *gin.Context) {
	if !schemaGuard(c) {
		return
	}
	id, ok := pathUUID(c, "id", "人物 ID ")
	if !ok {
		return
	}
	faces, total, err := ai_repo.ListPersonFaces(id, queryInt(c, "limit", 100, 1, 500), queryInt(c, "offset", 0, 0, 1<<30))
	if err != nil {
		fail(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"faces": faces, "total": total})
}

// UpdatePerson 更新人物名称；name 为空白串时清除命名，目标不存在时返 404。
func UpdatePerson(c *gin.Context) {
	if !schemaGuard(c) {
		return
	}
	id, ok := pathUUID(c, "id", "人物 ID ")
	if !ok {
		return
	}
	var req struct {
		Name *string `json:"name"`
	}
	if !bindJSON(c, &req) {
		return
	}
	if req.Name != nil {
		trimmed := strings.TrimSpace(*req.Name)
		if trimmed == "" {
			req.Name = nil
		} else {
			req.Name = &trimmed
		}
	}
	if err := ai_repo.RenamePerson(id, req.Name); err != nil {
		writePersonError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"updated": true})
}

// DeletePerson 在聚类锁保护下删除人物分组并失效聚类缓存；关联人脸退回未分配状态，不删除媒体文件。
func DeletePerson(c *gin.Context) {
	e := engine(c)
	if e == nil || !schemaGuard(c) {
		return
	}
	id, ok := pathUUID(c, "id", "人物 ID ")
	if !ok {
		return
	}
	e.ClusterLock()
	defer e.ClusterUnlock()
	if err := ai_repo.DeletePerson(id); err != nil {
		writePersonError(c, err)
		return
	}
	e.Cluster().Invalidate()
	c.JSON(http.StatusOK, gin.H{"deleted": true})
}

// MergePersons 在聚类锁保护下将 source_ids（过滤掉 target_id 自身）的人脸合并到 target_id 并失效聚类缓存。
func MergePersons(c *gin.Context) {
	e := engine(c)
	if e == nil || !schemaGuard(c) {
		return
	}
	var req struct {
		SourceIDs []string `json:"source_ids"`
		TargetID  string   `json:"target_id"`
	}
	if !bindJSON(c, &req) {
		return
	}
	target, err := uuid.Parse(strings.TrimSpace(req.TargetID))
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "target_id 非法"})
		return
	}
	parsed, ok := bodyUUIDs(c, "source_ids", req.SourceIDs)
	if !ok {
		return
	}
	sources := make([]uuid.UUID, 0, len(parsed))
	for _, id := range parsed {
		if id != target {
			sources = append(sources, id)
		}
	}
	if len(sources) == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "source_ids 不能为空且不能包含 target_id"})
		return
	}

	e.ClusterLock()
	defer e.ClusterUnlock()
	moved, err := ai_repo.MergePersons(sources, target)
	if err != nil {
		writePersonError(c, err)
		return
	}
	e.Cluster().Invalidate()
	c.JSON(http.StatusOK, gin.H{"moved_faces": moved})
}

// AssignFaces 在聚类锁保护下人工指派人脸归属并失效聚类缓存；person_id 为空或 null 表示移出分组。
func AssignFaces(c *gin.Context) {
	e := engine(c)
	if e == nil || !schemaGuard(c) {
		return
	}
	var req struct {
		FaceIDs  []string `json:"face_ids"`
		PersonID *string  `json:"person_id"` // null 表示移出分组
	}
	if !bindJSON(c, &req) {
		return
	}
	if len(req.FaceIDs) == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "face_ids 不能为空"})
		return
	}
	faces, ok := bodyUUIDs(c, "face_ids", req.FaceIDs)
	if !ok {
		return
	}

	var personID *uuid.UUID
	if req.PersonID != nil && strings.TrimSpace(*req.PersonID) != "" {
		id, err := uuid.Parse(strings.TrimSpace(*req.PersonID))
		if err != nil {
			c.JSON(http.StatusBadRequest, gin.H{"error": "person_id 非法"})
			return
		}
		personID = &id
	}

	e.ClusterLock()
	defer e.ClusterUnlock()
	if err := ai_repo.ReassignFaces(faces, personID); err != nil {
		writePersonError(c, err)
		return
	}
	e.Cluster().Invalidate()
	c.JSON(http.StatusOK, gin.H{"assigned": len(faces)})
}

// Recluster 在聚类锁保护下执行人脸聚类（限时 30 分钟）。
// 默认仅归类未分配的人脸（保留现有人物与人工命名）；reset=true 会清空全部分组重新聚类，须由调用方显式确认。
func Recluster(c *gin.Context) {
	e := engine(c)
	if e == nil || !schemaGuard(c) {
		return
	}
	var req struct {
		Reset bool `json:"reset"`
	}
	if !bindJSON(c, &req) {
		return
	}

	e.ClusterLock()
	defer e.ClusterUnlock()

	ctx, cancel := context.WithTimeout(c.Request.Context(), 30*time.Minute)
	defer cancel()

	result, err := e.Cluster().Recluster(ctx, req.Reset)
	if err != nil {
		fail(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{
		"assigned":   result.Assigned,
		"new_person": result.NewPerson,
		"pending":    result.Pending,
		"reset":      req.Reset,
	})
}

func writePersonError(c *gin.Context, err error) {
	if errors.Is(err, ai_repo.ErrPersonMissing) {
		c.JSON(http.StatusNotFound, gin.H{"error": err.Error()})
		return
	}
	fail(c, err)
}
