package ai_handler

import (
	"context"
	"net/http"
	"strings"
	"time"

	"github.com/gin-gonic/gin"

	"monarch/internal/config"
	"monarch/internal/model"
	"monarch/internal/service/ai"
)

// Status 处理 GET /API/ai/status
func Status(c *gin.Context) {
	e := engine(c)
	if e == nil {
		return
	}
	if c.Query("refresh") == "true" {
		e.RefreshDiagnostics()
	}
	c.JSON(http.StatusOK, e.Status(c.Request.Context()))
}

func Progress(c *gin.Context) {
	if e := engine(c); e != nil {
		c.JSON(http.StatusOK, e.Progress(c.Request.Context()))
	}
}

func ChatInfo(c *gin.Context) {
	if e := engine(c); e != nil {
		if c.Query("refresh") == "true" {
			e.OllamaProvider().RefreshModels()
		}
		c.JSON(http.StatusOK, e.ChatInfo(c.Request.Context()))
	}
}

// StartModel 处理 POST /API/ai/process/:capability/start：预热（拉起进程/模型）。
func StartModel(c *gin.Context) {
	e := engine(c)
	if e == nil {
		return
	}
	capability := c.Param("capability")

	ctx, cancel := context.WithTimeout(c.Request.Context(), 3*time.Minute)
	defer cancel()

	switch capability {
	case model.CapVLM, model.CapCleanup:
		if err := e.OllamaProvider().EnsureReady(ctx, e.ResolveVLMModel()); err != nil {
			fail(c, err)
			return
		}
	case model.CapPHash:
		c.JSON(http.StatusOK, gin.H{"started": true, "message": "pHash 在服务进程内完成，无需启动"})
		return
	default:
		sidecar := e.Sidecar(capability)
		if sidecar == nil {
			c.JSON(http.StatusBadRequest, gin.H{"error": "未知能力: " + capability})
			return
		}
		if err := sidecar.Warm(ctx); err != nil {
			fail(c, err)
			return
		}
	}
	c.JSON(http.StatusOK, gin.H{"started": true, "capability": capability})
}

func StopModel(c *gin.Context) {
	e := engine(c)
	if e == nil {
		return
	}
	capability := c.Param("capability")

	switch capability {
	case model.CapVLM, model.CapCleanup:
		e.OllamaProvider().StopServer()
	case model.CapPHash:
		c.JSON(http.StatusOK, gin.H{"stopped": true, "message": "pHash 无常驻进程"})
		return
	default:
		sidecar := e.Sidecar(capability)
		if sidecar == nil {
			c.JSON(http.StatusBadRequest, gin.H{"error": "未知能力: " + capability})
			return
		}
		sidecar.Stop()
	}
	c.JSON(http.StatusOK, gin.H{"stopped": true, "capability": capability})
}

// RebuildIndex 处理 POST /API/ai/index/rebuild：丢弃并重建内存向量索引。
func RebuildIndex(c *gin.Context) {
	e := engine(c)
	if e == nil || !schemaGuard(c) {
		return
	}
	e.Index().Invalidate()
	if err := e.Index().Reload(c.Request.Context()); err != nil {
		fail(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"vectors": e.Index().VectorCount()})
}

func settingsPayload(e *ai.Engine) gin.H {
	cfg := e.Config()
	return gin.H{
		"idle_timeout_seconds": int(cfg.IdleTimeout.Seconds()),
		"job_timeout_seconds":  int(cfg.JobTimeout.Seconds()),
		"batch_size":           cfg.BatchSize,
		"max_attempts":         cfg.MaxAttempts,
		"device":               cfg.Device,
		"auto_capabilities":    e.AutoCapabilities(),
		"vlm_model":            e.VLMModel(),
		"config_path":          e.ConfigPath(),
	}
}

func ListCapabilities(c *gin.Context) {
	e := engine(c)
	if e == nil || !schemaGuard(c) {
		return
	}
	specs := e.CapabilitySpecs()
	items := make([]gin.H, 0, len(specs))
	for _, spec := range specs {
		items = append(items, gin.H{
			"capability":          spec.Capability,
			"label":               spec.Label,
			"description":         spec.Description,
			"input_tier":          spec.InputTier,
			"tier_note":           spec.TierNote,
			"executor":            spec.Executor,
			"input_sig":           spec.InputSig,
			"executor_candidates": e.ExecutorCandidates(spec.Capability, spec.Executor),
		})
	}
	c.JSON(http.StatusOK, gin.H{
		"capabilities": items,
		"settings":     settingsPayload(e),
	})
}

func GetSettings(c *gin.Context) {
	e := engine(c)
	if e == nil {
		return
	}
	body := settingsPayload(e)
	body["all_capabilities"] = model.AllCapabilities
	c.JSON(http.StatusOK, body)
}

func UpdateSettings(c *gin.Context) {
	e := engine(c)
	if e == nil {
		return
	}
	var req config.RuntimeConfig
	if !bindJSON(c, &req) {
		return
	}

	if req.AutoCapabilities != nil {
		for _, capability := range *req.AutoCapabilities {
			if capability == model.CapCleanup {
				c.JSON(http.StatusBadRequest, gin.H{"error": "低价值媒体筛选仅支持手动触发"})
				return
			}
			if !model.IsValidCapability(capability) {
				c.JSON(http.StatusBadRequest, gin.H{"error": "未知能力: " + capability})
				return
			}
		}
	}
	if req.VLMModel != nil && strings.TrimSpace(*req.VLMModel) != "" {
		normalized, err := e.NormalizeModel(*req.VLMModel)
		if err != nil {
			c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
			return
		}
		req.VLMModel = &normalized
	}

	if err := e.UpdateRuntime(req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	if req.VLMModel != nil && strings.TrimSpace(*req.VLMModel) == "" {
		e.ResolveVLMModel()
	}
	e.Wake()
	c.JSON(http.StatusOK, settingsPayload(e))
}
