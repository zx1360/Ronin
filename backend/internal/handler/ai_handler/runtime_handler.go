package ai_handler

// 处理 AI 引擎状态与进度查询、能力清单、模型/侧车进程启停、内存索引重建及运行时配置更新。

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

// Status 返回 AI 引擎综合状态；refresh=true 时先刷新侧车与 Ollama 诊断探测。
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

// Progress 返回轻量级队列处理进度摘要，供前端高频轮询。
func Progress(c *gin.Context) {
	if e := engine(c); e != nil {
		c.JSON(http.StatusOK, e.Progress(c.Request.Context()))
	}
}

// StartModel 按能力预热对应执行进程或模型（限时 3 分钟）；
// vlm/cleanup 拉起 Ollama，侧车能力执行 Warm，pHash 为进程内实现直接返回成功。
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

// StopModel 停止指定能力对应的常驻进程（vlm/cleanup 停自拉 Ollama，侧车停对应子进程，pHash 无常驻进程）。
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

// RebuildIndex 丢弃并从数据库全量重建内存向量索引。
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

// ListCapabilities 返回各能力的输入档位、执行者签名、可用候选列表及当前运行时设置。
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

// GetSettings 返回当前 AI 运行时配置、配置文件路径及全部受支持能力列表。
func GetSettings(c *gin.Context) {
	e := engine(c)
	if e == nil {
		return
	}
	body := settingsPayload(e)
	body["all_capabilities"] = model.AllCapabilities
	c.JSON(http.StatusOK, body)
}

// UpdateSettings 局部校验并持久化 AI 运行时配置并唤醒 worker；
// cleanup 禁止加入自动能力，置空 vlm_model 时会触发默认模型重新解析。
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
