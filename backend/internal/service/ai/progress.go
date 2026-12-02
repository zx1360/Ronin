package ai

// 轻量运行进度轮询快照、对话模型元信息查询及诊断缓存刷新。

import (
	"context"

	"monarch/internal/model"
	"monarch/internal/repository/ai_repo"
)

// Progress 只读取队列和内存进程状态，不探测外部依赖或统计媒体产物。
type Progress struct {
	Enabled      bool                     `json:"enabled"`
	SchemaReady  bool                     `json:"schema_ready"`
	Started      bool                     `json:"started"`
	Paused       bool                     `json:"paused"`
	Queue        []model.AiCapabilityStat `json:"queue"`
	PendingTotal int                      `json:"pending_total"`
	FailedTotal  int                      `json:"failed_total"`
	LastRun      *RunInfo                 `json:"last_run"`
	Index        IndexState               `json:"index"`
	Cluster      ClusterState             `json:"cluster"`
	Sidecars     []SidecarProcessState    `json:"sidecars"`
	Ollama       OllamaProcessState       `json:"ollama"`
}

// Progress 返回面向高频轮询的轻量运行进度，仅读取队列统计与进程内存状态。
func (e *Engine) Progress(ctx context.Context) *Progress {
	cfg := e.Config()
	state := &Progress{
		Enabled: cfg.Enabled, SchemaReady: ai_repo.SchemaReady(ctx), Started: e.started,
		Paused: e.paused.Load(), LastRun: e.LastRun(), Cluster: e.cluster.State(),
		Index:  IndexState{Model: cfg.EmbedModel, Vectors: e.index.VectorCount(), Loaded: e.index.Loaded()},
		Ollama: e.ollama.ProcessState(), Sidecars: []SidecarProcessState{},
	}
	state.Index.MemoryBytes = int64(state.Index.Vectors) * int64(dimEstimate)
	state.Ollama.ActiveModel, state.Ollama.LastSwitch = e.ActiveModel(), e.LastSwitchNotice()
	for _, sidecar := range []*Sidecar{e.embed, e.face, e.ocr} {
		state.Sidecars = append(state.Sidecars, sidecar.ProcessState())
	}
	if cfg.Enabled && state.SchemaReady {
		state.Queue, _ = ai_repo.Stats()
		for _, item := range state.Queue {
			state.PendingTotal += item.Pending + item.Running
			state.FailedTotal += item.Failed
		}
	}
	return state
}

// ChatInfo 描述对话页所需的默认模型、活跃模型、候选列表与上下文配置。
type ChatInfo struct {
	Model            string              `json:"model"`
	ActiveModel      string              `json:"active_model"`
	Candidates       []ExecutorCandidate `json:"candidates"`
	NumCtx           int                 `json:"num_ctx"`
	KeepAliveSeconds int                 `json:"keep_alive_seconds"`
	Ready            bool                `json:"ready"`
}

// ChatInfo 汇总当前对话可用模型候选、显存活跃模型与 Ollama 就绪状态。
func (e *Engine) ChatInfo(ctx context.Context) ChatInfo {
	cfg := e.Config()
	info := ChatInfo{Model: e.VLMModel(), ActiveModel: e.ActiveModel(), NumCtx: cfg.OllamaVLMCTX,
		KeepAliveSeconds: int(cfg.OllamaKeepAlive.Seconds()), Candidates: []ExecutorCandidate{}}
	if cfg.Enabled {
		info.Ready = e.ollama.State(ctx, info.Model).ModelReady
		info.Candidates = e.ExecutorCandidates(model.CapVLM, "ollama:"+info.Model)
	}
	return info
}

// RefreshDiagnostics 清空 Ollama 模型列表缓存与 Python 侧车依赖探测缓存，供手动重新检测。
func (e *Engine) RefreshDiagnostics() {
	e.ollama.RefreshModels()
	e.probe.clear()
}
