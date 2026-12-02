package ai

// 后台单 worker 任务调度、增量对账入队以及各类 AI 能力的批处理执行器。

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"log"
	"slices"
	"time"

	"github.com/google/uuid"

	"monarch/internal/model"
	"monarch/internal/repository/ai_repo"
)

const (
	reconcileInitialDelay   = 5 * time.Second
	reconcileActiveInterval = 60 * time.Second
	reconcileIdleInterval   = 10 * time.Minute
	reconcileBatch          = 5000
	workerIdleInterval      = 5 * time.Second
	workerMaxInterval       = time.Minute
	vlmBatchMax             = 4
)

var capabilityPriority = map[string]int{
	model.CapPHash: 10,
	model.CapEmbed: 20,
	model.CapFace:  30,
	model.CapOCR:   40,
	model.CapVLM:   100,
}

func (e *Engine) reconcileLoop(ctx context.Context) {
	timer := time.NewTimer(reconcileInitialDelay)
	defer timer.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-e.reconcileWake:
		case <-timer.C:
		}
		timer.Reset(e.reconcileOnce())
	}
}

func (e *Engine) reconcileOnce() time.Duration {
	autoCaps := e.AutoCapabilities()
	inserted := int64(0)
	failed := false
	for _, capability := range autoCaps {
		n, err := ai_repo.EnqueueMissing(capability, reconcileBatch,
			capabilityPriority[capability], e.InputSignature(capability))
		if err != nil {
			log.Printf("[AI] 补充入队 %s 失败: %v", capability, err)
			failed = true
			continue
		}
		inserted += n
	}
	if inserted > 0 {
		log.Printf("[AI] 入库自动入队 %d 条任务（能力: %v）", inserted, autoCaps)
		e.Wake()
		return reconcileActiveInterval
	}
	if failed {
		return reconcileActiveInterval
	}
	return reconcileIdleInterval
}

func (e *Engine) workerLoop(ctx context.Context) {
	timer := time.NewTimer(workerIdleInterval)
	defer timer.Stop()
	interval := workerIdleInterval
	for {
		select {
		case <-ctx.Done():
			return
		case <-e.wake:
			timer.Stop()
			interval = workerIdleInterval
		case <-timer.C:
		}
		if e.paused.Load() {
			continue
		}
		workedAny := false
		for ctx.Err() == nil {
			worked, err := e.runOneBatch(ctx)
			if err != nil {
				log.Printf("[AI] 批次执行异常: %v", err)
				break
			}
			if !worked {
				break
			}
			workedAny = true
		}
		if workedAny {
			interval = workerIdleInterval
		}
		timer.Reset(interval)
		interval = min(interval*2, workerMaxInterval)
	}
}

func (e *Engine) runOneBatch(ctx context.Context) (bool, error) {
	if e.paused.Load() {
		return false, nil
	}

	pending, err := ai_repo.PendingCapabilities(ctx)
	if err != nil {
		return false, err
	}
	for _, capability := range model.AllCapabilities {
		if ctx.Err() != nil {
			return false, ctx.Err()
		}
		if !slices.Contains(pending, capability) {
			continue
		}
		if ready, _ := e.CapabilityReady(ctx, capability); !ready {
			continue
		}

		claimed, err := ai_repo.Claim(capability, e.batchLimit(capability))
		if err != nil {
			return false, err
		}
		if len(claimed) == 0 {
			continue
		}
		e.executeBatch(ctx, capability, claimed)
		return true, nil
	}
	return false, nil
}

func (e *Engine) batchLimit(capability string) int {
	if capability == model.CapCleanup {
		return 1
	}
	limit := e.Config().BatchSize
	if capability == model.CapVLM && limit > vlmBatchMax {
		limit = vlmBatchMax
	}
	return max(1, limit)
}

func (e *Engine) executeBatch(parent context.Context, capability string, claimed []ai_repo.ClaimedJob) {
	cfg := e.Config()
	batchCtx, cancel := context.WithTimeout(parent, cfg.JobTimeout)

	info := RunInfo{
		Capability: capability,
		Total:      len(claimed),
		StartedAt:  time.Now(),
		Running:    true,
	}
	// 在同一把锁下检查暂停并登记运行态与取消函数，避免与 PauseRun 交错遗留陈旧取消标记。
	e.runMu.Lock()
	if e.paused.Load() {
		e.runMu.Unlock()
		cancel()
		ids := make([]int64, 0, len(claimed))
		for _, job := range claimed {
			ids = append(ids, job.JobID)
		}
		if err := ai_repo.ReleaseRunning(ids); err != nil {
			log.Printf("[AI] 释放已认领任务失败: %v", err)
		}
		return
	}
	e.runCancel = cancel
	copied := info
	e.lastRun = &copied
	e.runMu.Unlock()

	defer func() {
		info.Running = false
		e.finishRun(info)
		cancel()
	}()

	mediaIDs := make([]string, 0, len(claimed))
	jobByMedia := make(map[string]int64, len(claimed))
	for _, job := range claimed {
		key := job.MediaID.String()
		mediaIDs = append(mediaIDs, key)
		jobByMedia[key] = job.JobID
	}

	spec, ok := e.capabilitySpec(capability)
	if !ok {
		e.failJobs(claimed, capability, "未知能力: "+capability)
		info.Failed = len(claimed)
		return
	}

	succeeded := make(map[string]bool, len(claimed))
	failed := map[string]string{}
	if capability == model.CapCleanup {
		e.runCleanup(batchCtx, claimed, succeeded, failed)
	} else {
		items, missing, err := e.resolveItems(batchCtx, capability, mediaIDs)
		if err != nil {
			e.finishRun(info)
			cancelled := e.cancelRequested.Swap(false)
			switched := e.TakeSwitchAbort()
			if parent.Err() != nil || cancelled || switched {
				ids := make([]int64, 0, len(claimed))
				for _, job := range claimed {
					ids = append(ids, job.JobID)
				}
				if relErr := ai_repo.ReleaseRunning(ids); relErr != nil {
					log.Printf("[AI] 释放任务失败: %v", relErr)
				}
				return
			}
			e.failJobs(claimed, capability, fmt.Sprintf("解析媒体失败: %v", err))
			info.Failed = len(claimed)
			return
		}
		for _, id := range missing {
			failed[id] = "媒体文件缺失或未生成派生图"
		}

		switch capability {
		case model.CapPHash:
			e.runPHash(items, spec.InputSig, succeeded, failed)
		case model.CapEmbed:
			e.runEmbed(batchCtx, items, spec.InputSig, succeeded, failed)
		case model.CapFace:
			e.runFace(batchCtx, items, spec.InputSig, jobByMedia, succeeded, failed)
		case model.CapOCR:
			e.runOCR(batchCtx, items, spec.InputSig, succeeded, failed)
		case model.CapVLM:
			e.runVLM(batchCtx, items, spec.InputSig, succeeded, failed)
		default:
			for _, item := range items {
				failed[item.MediaID] = "未知能力: " + capability
			}
		}
	}

	var doneJobIDs, failedJobIDs []int64
	failedErrs := make(map[int64]string)
	for mediaID, jobID := range jobByMedia {
		if succeeded[mediaID] {
			doneJobIDs = append(doneJobIDs, jobID)
			continue
		}
		failedJobIDs = append(failedJobIDs, jobID)
		failedErrs[jobID] = firstNonEmpty(failed[mediaID], "未返回处理结果")
	}

	if err := ai_repo.FinishDone(doneJobIDs, spec.InputSig); err != nil {
		log.Printf("[AI] 标记任务完成失败: %v", err)
	}
	// 先摘除 runCancel 与运行态，再无短路同时消费主动中断与模型抢占标记，避免状态泄漏到下一批。
	info.Running = false
	info.Processed = len(doneJobIDs)
	info.Failed = len(failedJobIDs)
	e.finishRun(info)
	cancelled := e.cancelRequested.Swap(false)
	switched := e.TakeSwitchAbort()
	if parent.Err() != nil || cancelled || switched {
		if err := ai_repo.ReleaseRunning(failedJobIDs); err != nil {
			log.Printf("[AI] 释放任务失败: %v", err)
		}
	} else if len(failedErrs) > 0 {
		if err := ai_repo.FinishFailedEach(failedErrs, cfg.MaxAttempts, spec.InputSig); err != nil {
			log.Printf("[AI] 标记任务失败失败: %v", err)
		}
	}

	log.Printf("[AI] %s 批次完成: 成功 %d / 失败 %d（本批 %d 条）",
		capability, info.Processed, info.Failed, info.Total)
}

func (e *Engine) failJobs(claimed []ai_repo.ClaimedJob, capability, reason string) {
	ids := make([]int64, 0, len(claimed))
	for _, job := range claimed {
		ids = append(ids, job.JobID)
	}
	if err := ai_repo.FinishFailed(ids, reason, e.Config().MaxAttempts, e.InputSignature(capability)); err != nil {
		log.Printf("[AI] 标记批次失败状态时出错: %v", err)
	}
}

func (e *Engine) runPHash(items []MediaItem, inputSig string, succeeded map[string]bool, failed map[string]string) {
	for _, item := range items {
		mediaID, err := uuid.Parse(item.MediaID)
		if err != nil {
			failed[item.MediaID] = "媒体 ID 非法"
			continue
		}
		hash := ComputePHash(item.Path)
		if err := ai_repo.SavePHash(mediaID, hash, inputSig); err != nil {
			failed[item.MediaID] = err.Error()
			continue
		}
		e.index.PutPHash(mediaID, hash)
		succeeded[item.MediaID] = true
	}
}

type embedPayload struct {
	Dim   int     `json:"dim"`
	Scale float32 `json:"scale"`
	Vec   string  `json:"vec"`
}

func (e *Engine) runEmbed(ctx context.Context, items []MediaItem, inputSig string, succeeded map[string]bool, failed map[string]string) {
	embedModel := e.Config().EmbedModel
	results, err := e.embed.RunBatch(ctx, map[string]any{"model": embedModel}, toSidecarItems(items))
	if err != nil {
		failAllItems(items, failed, err)
		return
	}

	writes := make([]ai_repo.EmbeddingWrite, 0, len(results))
	for _, res := range results {
		if !res.OK {
			failed[res.ID] = firstNonEmpty(res.Error, "侧车未返回向量")
			continue
		}
		var payload embedPayload
		if err := json.Unmarshal(res.Result, &payload); err != nil {
			failed[res.ID] = fmt.Sprintf("解析向量结果失败: %v", err)
			continue
		}
		raw, err := base64.StdEncoding.DecodeString(payload.Vec)
		if err != nil || len(raw) != payload.Dim {
			failed[res.ID] = "向量长度与维度不一致"
			continue
		}
		mediaID, err := uuid.Parse(res.ID)
		if err != nil {
			failed[res.ID] = "媒体 ID 非法"
			continue
		}
		writes = append(writes, ai_repo.EmbeddingWrite{
			MediaID:  mediaID,
			Kind:     "image",
			Model:    embedModel,
			Dim:      payload.Dim,
			Scale:    payload.Scale,
			Vec:      raw,
			InputSig: inputSig,
		})
	}

	if err := ai_repo.SaveEmbeddings(writes); err != nil {
		for _, w := range writes {
			failed[w.MediaID.String()] = err.Error()
		}
		return
	}
	for _, w := range writes {
		e.index.PutVector(w.MediaID, w.Dim, w.Scale, w.Vec)
		succeeded[w.MediaID.String()] = true
	}
}

type facePayload struct {
	Faces []struct {
		BBox      []float32 `json:"bbox"`
		Det       float64   `json:"det"`
		Quality   float64   `json:"quality"`
		Embedding string    `json:"embedding"`
	} `json:"faces"`
}

func (e *Engine) runFace(ctx context.Context, items []MediaItem, inputSig string, jobs map[string]int64, succeeded map[string]bool, failed map[string]string) {
	results, err := e.face.RunBatch(ctx, nil, toSidecarItems(items))
	if err != nil {
		failAllItems(items, failed, err)
		return
	}

	e.ClusterLock()
	defer e.ClusterUnlock()
	var assigned []ai_repo.FaceEmbedding
	var changed bool
	for _, res := range results {
		if ctx.Err() != nil {
			failed[res.ID] = ctx.Err().Error()
			continue
		}
		if !res.OK {
			failed[res.ID] = firstNonEmpty(res.Error, "侧车未返回人脸结果")
			continue
		}
		mediaID, err := uuid.Parse(res.ID)
		if err != nil {
			failed[res.ID] = "媒体 ID 非法"
			continue
		}

		var payload facePayload
		if err := json.Unmarshal(res.Result, &payload); err != nil {
			failed[res.ID] = fmt.Sprintf("解析人脸结果失败: %v", err)
			continue
		}

		writes := make([]ai_repo.FaceWrite, 0, len(payload.Faces))
		for _, f := range payload.Faces {
			raw, err := base64.StdEncoding.DecodeString(f.Embedding)
			if err != nil || len(raw) != 512*4 {
				continue
			}
			quality := f.Quality
			if quality <= 0 {
				quality = faceQuality(f.Det, f.BBox)
			}
			writes = append(writes, ai_repo.FaceWrite{
				ID:        uuid.New(),
				MediaID:   mediaID,
				Box:       f.BBox,
				DetScore:  f.Det,
				Quality:   quality,
				Embedding: raw,
			})
		}

		added, hadAssignments, err := ai_repo.ReplaceFaces(jobs[res.ID], mediaID, writes, inputSig)
		if err != nil {
			failed[res.ID] = err.Error()
			continue
		}
		succeeded[res.ID] = true
		changed = changed || hadAssignments
		for _, face := range added {
			assigned = append(assigned, ai_repo.FaceEmbedding{
				ID: face.ID, MediaID: mediaID, Quality: face.Quality,
				Vector: ai_repo.DecodeFloat32(face.Embedding),
			})
		}
	}

	if changed {
		e.cluster.Invalidate()
	}
	if err := e.cluster.AssignIncremental(ctx, assigned); err != nil {
		log.Printf("[AI] 人脸增量归并失败: %v", err)
	}
}

type ocrPayload struct {
	Text string `json:"text"`
}

func (e *Engine) runOCR(ctx context.Context, items []MediaItem, inputSig string, succeeded map[string]bool, failed map[string]string) {
	results, err := e.ocr.RunBatch(ctx, nil, toSidecarItems(items))
	if err != nil {
		failAllItems(items, failed, err)
		return
	}

	for _, res := range results {
		if !res.OK {
			failed[res.ID] = firstNonEmpty(res.Error, "侧车未返回 OCR 结果")
			continue
		}
		var payload ocrPayload
		if err := json.Unmarshal(res.Result, &payload); err != nil {
			failed[res.ID] = fmt.Sprintf("解析 OCR 结果失败: %v", err)
			continue
		}
		mediaID, err := uuid.Parse(res.ID)
		if err != nil {
			failed[res.ID] = "媒体 ID 非法"
			continue
		}
		if err := ai_repo.SaveOCR(mediaID, payload.Text, inputSig); err != nil {
			failed[res.ID] = err.Error()
			continue
		}
		succeeded[res.ID] = true
	}
}

func (e *Engine) runVLM(ctx context.Context, items []MediaItem, inputSig string, succeeded map[string]bool, failed map[string]string) {
	modelName := e.VLMModel()
	lease := e.UseModel(ctx, modelName, "VLM 自动标注", ModelBackground)
	defer lease.Release()
	if lease.Notice != "" {
		log.Printf("[AI] %s", lease.Notice)
	}
	ctx = lease.Context()

	for i, item := range items {
		if ctx.Err() != nil {
			for _, rest := range items[i:] {
				failed[rest.MediaID] = "批次已中断"
			}
			return
		}
		mediaID, err := uuid.Parse(item.MediaID)
		if err != nil {
			failed[item.MediaID] = "媒体 ID 非法"
			continue
		}
		result, err := e.ollama.Generate(ctx, modelName, item.Path)
		if err != nil {
			failed[item.MediaID] = err.Error()
			continue
		}
		if err := ai_repo.SaveVLM(mediaID, result.Caption, result.Tags, inputSig); err != nil {
			failed[item.MediaID] = err.Error()
			continue
		}
		succeeded[item.MediaID] = true
	}
}

func toSidecarItems(items []MediaItem) []SidecarItem {
	out := make([]SidecarItem, 0, len(items))
	for _, item := range items {
		out = append(out, SidecarItem{ID: item.MediaID, Path: item.Path})
	}
	return out
}

func failAllItems(items []MediaItem, failed map[string]string, err error) {
	for _, item := range items {
		failed[item.MediaID] = err.Error()
	}
}

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if v != "" {
			return v
		}
	}
	return ""
}

// Paused 报告后台 AI 队列当前是否处于暂停状态。
func (e *Engine) Paused() bool { return e.paused.Load() }

// PauseRun 将后台 AI 队列置为暂停并持久化；若当前有批次运行则取消其上下文并退回未完成任务，返回是否中断了运行中批次。
func (e *Engine) PauseRun() bool {
	e.paused.Store(true)
	e.persistPaused(true)

	e.runMu.Lock()
	var cancel context.CancelFunc
	if e.lastRun != nil && e.lastRun.Running && e.runCancel != nil {
		e.cancelRequested.Store(true)
		cancel = e.runCancel
	}
	e.runMu.Unlock()
	if cancel != nil {
		cancel()
		return true
	}
	return false
}

// ResumeRun 解除后台 AI 队列暂停状态、持久化设置并立即唤醒 worker。
func (e *Engine) ResumeRun() {
	e.cancelRequested.Store(false)
	e.paused.Store(false)
	e.persistPaused(false)
	e.Wake()
}

func (e *Engine) finishRun(info RunInfo) {
	info.Running = false
	copied := info
	e.runMu.Lock()
	e.runCancel = nil
	e.lastRun = &copied
	e.runMu.Unlock()
}
