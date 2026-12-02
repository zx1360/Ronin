package ai_handler

// 处理 AI 后台任务队列查询、失败定位、批量入队、重试、重生成与暂停/恢复控制。

import (
	"net/http"
	"strings"

	"github.com/gin-gonic/gin"

	"monarch/internal/model"
	"monarch/internal/repository/ai_repo"
)

// ListJobs 按能力与状态分页查询 AI 任务队列（limit 默认 50，上限 500）。
func ListJobs(c *gin.Context) {
	if !schemaGuard(c) {
		return
	}
	capability := strings.TrimSpace(c.Query("capability"))
	if capability != "" && !model.IsValidCapability(capability) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "未知能力: " + capability})
		return
	}
	limit := queryInt(c, "limit", 50, 1, 500)
	offset := queryInt(c, "offset", 0, 0, 1<<30)

	jobs, total, err := ai_repo.ListJobs(capability, strings.TrimSpace(c.Query("status")), limit, offset)
	if err != nil {
		fail(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"jobs": jobs, "total": total, "limit": limit, "offset": offset})
}

// ListFailures 分页返回失败任务及其媒体路径与软删除标记，
// 供界面展示缩略图、定位文件并直接复用画廊软删除处理无用媒体。
func ListFailures(c *gin.Context) {
	if !schemaGuard(c) {
		return
	}
	capability := strings.TrimSpace(c.Query("capability"))
	if capability != "" && !model.IsValidCapability(capability) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "未知能力: " + capability})
		return
	}
	limit := queryInt(c, "limit", 60, 1, 500)
	offset := queryInt(c, "offset", 0, 0, 1<<30)

	items, total, err := ai_repo.ListFailures(capability, limit, offset)
	if err != nil {
		fail(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"failures": items, "total": total, "limit": limit, "offset": offset})
}

type enqueueRequest struct {
	Capabilities []string `json:"capabilities"`
	MediaIDs     []string `json:"media_ids"`
	Scope        string   `json:"scope"` // ids(有 media_ids 时默认) / missing(无 media_ids 时默认，全库补缺)
	Limit        int      `json:"limit"` // scope=missing 时的单次上限（<=0 或超限时取 200000）
}

// Enqueue 为指定能力批量入队任务并唤醒 worker。
// scope=missing 仅挑尚无该能力任务行的媒体，幂等可重复调用；scope=ids 须提供有效 media_ids。
func Enqueue(c *gin.Context) {
	e := engine(c)
	if e == nil || !schemaGuard(c) {
		return
	}

	var req enqueueRequest
	if !bindJSON(c, &req) {
		return
	}
	if len(req.Capabilities) == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "capabilities 不能为空"})
		return
	}
	for _, capability := range req.Capabilities {
		if !model.IsValidCapability(capability) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "未知能力: " + capability})
			return
		}
	}

	scope := strings.TrimSpace(req.Scope)
	if scope == "" {
		if len(req.MediaIDs) > 0 {
			scope = "ids"
		} else {
			scope = "missing"
		}
	}

	if scope != "ids" && scope != "missing" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "scope 必须为 ids 或 missing"})
		return
	}

	limit := req.Limit
	if limit <= 0 || limit > 200000 {
		limit = 200000
	}

	result := gin.H{}
	affected := map[string]int64{}

	if scope == "ids" {
		if len(req.MediaIDs) == 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "scope=ids 时必须提供 media_ids"})
			return
		}
		ids, ok := bodyUUIDs(c, "media_ids", req.MediaIDs)
		if !ok {
			return
		}
		for _, capability := range req.Capabilities {
			n, err := ai_repo.Enqueue(capability, ids, e.InputSignature(capability))
			if err != nil {
				fail(c, err)
				return
			}
			affected[capability] = n
		}
	} else {
		for _, capability := range req.Capabilities {
			n, err := ai_repo.EnqueueMissing(capability, limit, 50, e.InputSignature(capability))
			if err != nil {
				fail(c, err)
				return
			}
			affected[capability] = n
		}
	}

	result["enqueued"] = affected
	result["scope"] = scope
	e.Wake()
	c.JSON(http.StatusOK, result)
}

type retryRequest struct {
	Capability string   `json:"capability"`
	MediaIDs   []string `json:"media_ids"`
}

// Retry 将失败任务重置为待处理并唤醒 worker；capability 或 media_ids 留空表示扩大到全部能力或全部失败项。
func Retry(c *gin.Context) {
	e := engine(c)
	if e == nil || !schemaGuard(c) {
		return
	}

	var req retryRequest
	if !bindJSON(c, &req) {
		return
	}
	capability := strings.TrimSpace(req.Capability)
	if capability != "" && !model.IsValidCapability(capability) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "未知能力: " + capability})
		return
	}

	ids, ok := bodyUUIDs(c, "media_ids", req.MediaIDs)
	if !ok {
		return
	}

	n, err := ai_repo.RetryFailed(capability, ids)
	if err != nil {
		fail(c, err)
		return
	}
	e.Wake()
	c.JSON(http.StatusOK, gin.H{"retried": n})
}

type regenerateRequest struct {
	Capability string   `json:"capability"`
	MediaIDs   []string `json:"media_ids"` // 留空 = 全库重生成
}

// Regenerate 重生成单个能力的产物；指定 media_ids 时仅重排目标媒体，
// 留空则会清空该能力全库既有产物并重新排队全部未删除媒体（破坏性操作，须调用方二次确认）。
func Regenerate(c *gin.Context) {
	e := engine(c)
	if e == nil || !schemaGuard(c) {
		return
	}

	var req regenerateRequest
	if !bindJSON(c, &req) {
		return
	}
	capability := strings.TrimSpace(req.Capability)
	if !model.IsValidCapability(capability) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "未知能力: " + capability})
		return
	}
	// 逐条媒体重生成只是"重新入队指定媒体"，不清理全库产物
	if len(req.MediaIDs) > 0 {
		ids, ok := bodyUUIDs(c, "media_ids", req.MediaIDs)
		if !ok {
			return
		}
		n, err := ai_repo.RegenerateMedia(capability, ids, e.InputSignature(capability))
		if err != nil {
			fail(c, err)
			return
		}
		e.Wake()
		c.JSON(http.StatusOK, gin.H{"capability": capability, "scope": "ids", "enqueued": n})
		return
	}

	cleared, enqueued, err := ai_repo.Regenerate(capability, e.InputSignature(capability), 50)
	if err != nil {
		fail(c, err)
		return
	}
	switch capability {
	case model.CapPHash, model.CapEmbed:
		e.Index().Invalidate()
	case model.CapFace:
		e.Cluster().Invalidate()
	}
	e.Wake()
	c.JSON(http.StatusOK, gin.H{
		"capability": capability,
		"scope":      "all",
		"cleared":    cleared,
		"enqueued":   enqueued,
	})
}

// Cancel 中断当前批次并持久化暂停队列（仅中断而不暂停会导致 worker 立即认领下一批）；
// 恢复消费须调用 /API/ai/resume。
func Cancel(c *gin.Context) {
	e := engine(c)
	if e == nil {
		return
	}
	aborted := e.PauseRun()
	c.JSON(http.StatusOK, gin.H{
		"cancelled": aborted,
		"paused":    true,
		"message":   "处理队列已暂停；调用 /API/ai/resume 继续",
	})
}

// Resume 解除队列暂停并唤醒后台 worker 继续消费待处理任务。
func Resume(c *gin.Context) {
	e := engine(c)
	if e == nil {
		return
	}
	e.ResumeRun()
	c.JSON(http.StatusOK, gin.H{"paused": false})
}
