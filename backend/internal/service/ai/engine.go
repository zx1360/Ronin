// Package ai 实现按需启动、空闲退出的本地 AI 媒体处理层。
// 侧车与 Ollama 仅在有任务或对话时启动；任务队列持久化在 jobs 表；
// pHash 与 int8 量化向量精确扫描在 Go 进程内完成。
package ai

import (
	"context"
	"encoding/base64"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"runtime/debug"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/google/uuid"

	"monarch/internal/config"
	"monarch/internal/galleryfs"
	"monarch/internal/model"
	"monarch/internal/repository/ai_repo"
	"monarch/internal/repository/gallery_repo"
)

// Default 为全局 AI 引擎实例，在服务端启动时初始化并挂载。
var Default *Engine

// MediaItem 表示单条已解析输入图源的待处理媒体条目。
type MediaItem struct {
	MediaID string
	Path    string
	Tier    string
}

// Engine 统一管理 AI 侧车、Ollama、内存检索索引与单 worker 任务循环。
type Engine struct {
	rt      *runtimeStore
	started bool

	probe  *probeCache
	embed  *Sidecar
	text   *Sidecar
	face   *Sidecar
	ocr    *Sidecar
	ollama *Ollama

	index   *Index
	cluster *Clusterer
	arbiter modelArbiter

	wake          chan struct{}
	reconcileWake chan struct{}
	cancel        context.CancelFunc
	stopOnce      sync.Once
	loops         sync.WaitGroup

	runMu       sync.RWMutex
	lastRun     *RunInfo
	runCancelMu sync.Mutex
	runCancel   context.CancelFunc

	cancelRequested atomic.Bool
	paused          atomic.Bool
	pauseStore      *config.OpsStore
	clusterRun      sync.Mutex
}

// RunInfo 记录最近一次批量处理的进度快照，供状态接口轮询展示。
type RunInfo struct {
	Capability string    `json:"capability"`
	Total      int       `json:"total"`
	Processed  int       `json:"processed"`
	Failed     int       `json:"failed"`
	StartedAt  time.Time `json:"started_at"`
	Running    bool      `json:"running"`
}

// New 构造 AI 引擎并初始化各能力侧车、Ollama 客户端与内存索引（后台循环需调用 Start 启动）。
func New(store *config.ConfigStore, cfg config.AiConfig) *Engine {
	rt := newRuntimeStore(store, cfg)
	if store != nil {
		if m := store.Snapshot().VLMModel; m != nil {
			rt.vlmModel = *m
		}
	}
	sharedProbe := &probeCache{}
	e := &Engine{
		rt:            rt,
		probe:         sharedProbe,
		wake:          make(chan struct{}, 1),
		reconcileWake: make(chan struct{}, 1),
		index:         NewIndex(cfg.EmbedModel),
	}
	e.embed = newSidecarWithProbe("embed", cfg, e.Config, sharedProbe)
	e.text = newSidecarWithProbe("embed_text", cfg, e.Config, sharedProbe)
	e.face = newSidecarWithProbe("face", cfg, e.Config, sharedProbe)
	e.ocr = newSidecarWithProbe("ocr", cfg, e.Config, sharedProbe)
	e.ollama = NewOllama(cfg, e.Config)
	e.cluster = NewClusterer()
	return e
}

// SetPauseStore 绑定 ops_web.json 配置存储，用于读取和持久化 worker 暂停状态。
func (e *Engine) SetPauseStore(store *config.OpsStore) { e.pauseStore = store }

// Config 返回当前运行时 AI 配置快照。
func (e *Engine) Config() config.AiConfig { return e.rt.Config() }

// ConfigPath 返回运行时配置文件路径（空串表示仅使用内存配置）。
func (e *Engine) ConfigPath() string { return e.rt.StorePath() }

// Start 回收异常中断遗留的 running 任务，并启动空闲回收、对账入队与任务执行循环。
func (e *Engine) Start(parent context.Context) {
	cfg := e.Config()
	if !cfg.Enabled {
		log.Println("[AI] 已通过 AI_ENABLED=false 关闭，跳过启动")
		return
	}
	ctx, cancel := context.WithCancel(parent)
	e.cancel = cancel
	e.startLoop(ctx, e.reapLoop)
	if !ai_repo.SchemaReady(context.Background()) {
		log.Println("[AI] ai schema 未初始化，AI 能力停用（执行 references/db/sqlite.sql 后重启）")
		return
	}

	e.started = true
	e.paused.Store(e.initialPaused())
	if e.paused.Load() {
		log.Println("[AI] 任务队列初始为暂停（可在网页端「继续处理」）")
	}
	if e.ResolveVLMModel() == "" {
		log.Println("[AI] 本机没有可用的 Ollama 模型，标注能力将保持不可用")
	}
	if n, err := ai_repo.RecoverStaleRunning(0, cfg.MaxAttempts); err != nil {
		log.Printf("[AI] 回收孤儿任务失败: %v", err)
	} else if n > 0 {
		log.Printf("[AI] 已回收 %d 条中断任务", n)
	}

	e.startLoop(ctx, e.reconcileLoop)
	e.startLoop(ctx, e.workerLoop)

	log.Printf("[AI] 处理层已启动（批大小=%d 侧车空闲退出=%s ollama 空闲回收=%s 配置=%s）",
		cfg.BatchSize, cfg.IdleTimeout, cfg.OllamaIdle, e.ConfigPath())
}

func (e *Engine) startLoop(ctx context.Context, run func(context.Context)) {
	e.loops.Add(1)
	go func() {
		defer e.loops.Done()
		run(ctx)
	}()
}

// 轻量循环按空闲阈值回收侧车、Ollama、向量索引与人脸质心缓存，不查库或探测依赖。
func (e *Engine) reapLoop(ctx context.Context) {
	ticker := time.NewTicker(10 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			for _, sidecar := range e.sidecars() {
				sidecar.reapIdle()
			}
			idle := e.Config().OllamaIdle
			if idle <= 0 {
				idle = 120 * time.Second
			}
			e.ollama.reapIdle(idle)
			timeout := e.Config().IdleTimeout
			indexReleased := e.index.ReleaseIdle(timeout)
			if e.cluster.ReleaseIdle(timeout) || indexReleased {
				debug.FreeOSMemory()
			}
		}
	}
}

// Stop 幂等停止后台循环并回收全部侧车与自拉 Ollama 子进程。
func (e *Engine) Stop() {
	e.stopOnce.Do(func() {
		if e.cancel != nil {
			e.cancel()
		}
		for _, s := range e.sidecars() {
			s.Shutdown()
		}
		e.ollama.Shutdown()
		e.loops.Wait()
	})
}

func (e *Engine) initialPaused() bool {
	if e.pauseStore == nil {
		return true
	}
	if value := e.pauseStore.Snapshot().AiPaused; value != nil {
		return *value
	}
	return true
}

func (e *Engine) persistPaused(paused bool) {
	if e.pauseStore == nil {
		return
	}
	if err := e.pauseStore.Update(config.OpsSettings{AiPaused: &paused}); err != nil {
		log.Printf("[AI] 保存暂停状态失败: %v", err)
	}
}

// Wake 非阻塞唤醒任务 worker，立即检查待执行队列。
func (e *Engine) Wake() {
	select {
	case e.wake <- struct{}{}:
	default:
	}
}

// NotifyMediaImported 通知对账循环扫描新入库媒体并按自动能力入队。
func (e *Engine) NotifyMediaImported() {
	select {
	case e.reconcileWake <- struct{}{}:
	default:
	}
}

func (e *Engine) sidecars() []*Sidecar {
	return []*Sidecar{e.embed, e.text, e.face, e.ocr}
}

// MediaAbsPath 将相对路径解析为画廊原图目录下的绝对路径。
func MediaAbsPath(filePath string) string {
	return filepath.Join(config.AppConf.GalleryDir, galleryfs.Media, filepath.FromSlash(filePath))
}

// PreviewAbsPath 将相对路径解析为 256 预览图目录下的绝对路径；输入为空时返回空串。
func PreviewAbsPath(previewPath *string) string {
	if previewPath == nil || strings.TrimSpace(*previewPath) == "" {
		return ""
	}
	return filepath.Join(config.AppConf.GalleryDir, galleryfs.Preview, filepath.FromSlash(*previewPath))
}

// ThumbAbsPath 将相对路径解析为缩略图目录下的绝对路径；输入为空时返回空串。
func ThumbAbsPath(thumbPath *string) string {
	if thumbPath == nil || strings.TrimSpace(*thumbPath) == "" {
		return ""
	}
	return filepath.Join(config.AppConf.GalleryDir, galleryfs.Thumbs, filepath.FromSlash(*thumbPath))
}

func (e *Engine) resolveItems(ctx context.Context, capability string, mediaIDs []string) ([]MediaItem, []string, error) {
	ids, err := parseUUIDs(mediaIDs)
	if err != nil {
		return nil, nil, err
	}
	assets, err := fetchAssets(ids)
	if err != nil {
		return nil, nil, err
	}

	tier := e.inputTier(capability)
	items := make([]MediaItem, 0, len(assets))
	var missing []string
	for _, asset := range assets {
		source, err := resolveSource(ctx, mediaPaths{
			Preview: PreviewAbsPath(asset.PreviewPath),
			Thumb:   ThumbAbsPath(asset.ThumbPath),
			Media:   MediaAbsPath(asset.FilePath),
		}, tier, asset.ID)
		if err != nil {
			missing = append(missing, asset.ID.String())
			continue
		}
		items = append(items, MediaItem{MediaID: asset.ID.String(), Path: source.Path, Tier: source.Tier})
	}
	return items, missing, nil
}

// ResolveChatImages 把媒体 ID 批量解析为 base64（键为小写标准 UUID），返回不可用的 ID 列表。
func (e *Engine) ResolveChatImages(ctx context.Context, mediaIDs []string) (map[string]string, []string, error) {
	items, _, err := e.resolveItems(ctx, model.CapVLM, mediaIDs)
	if err != nil {
		return nil, nil, err
	}
	images := make(map[string]string, len(items))
	for _, item := range items {
		raw, err := os.ReadFile(item.Path)
		if err != nil {
			continue
		}
		images[item.MediaID] = base64.StdEncoding.EncodeToString(raw)
	}
	var missing []string
	for _, raw := range mediaIDs {
		trimmed := strings.TrimSpace(raw)
		if trimmed == "" {
			continue
		}
		key := strings.ToLower(trimmed)
		if parsed, err := uuid.Parse(trimmed); err == nil {
			key = parsed.String()
		}
		if _, ok := images[key]; !ok {
			missing = append(missing, trimmed)
		}
	}
	return images, missing, nil
}

// IgnoredDuplicates 返回用户已标记忽略的疑似重复媒体列表。
func (e *Engine) IgnoredDuplicates() ([]model.MediaAsset, error) {
	ids, err := ai_repo.ListDuplicateIgnoreIDs()
	if err != nil {
		return nil, err
	}
	return fetchAssets(ids)
}

func (e *Engine) setRun(info RunInfo) {
	copied := info
	e.runMu.Lock()
	e.lastRun = &copied
	e.runMu.Unlock()
}

// LastRun 返回最近一次批量运行的进度快照副本（未运行过时返回 nil）。
func (e *Engine) LastRun() *RunInfo {
	e.runMu.RLock()
	defer e.runMu.RUnlock()
	if e.lastRun == nil {
		return nil
	}
	copied := *e.lastRun
	return &copied
}

func parseUUIDs(raw []string) ([]uuid.UUID, error) {
	ids := make([]uuid.UUID, 0, len(raw))
	for _, s := range raw {
		id, err := uuid.Parse(strings.TrimSpace(s))
		if err != nil {
			return nil, fmt.Errorf("媒体 ID 非法: %s", s)
		}
		ids = append(ids, id)
	}
	return ids, nil
}

func fetchAssets(ids []uuid.UUID) ([]model.MediaAsset, error) {
	if len(ids) == 0 {
		return nil, nil
	}
	return gallery_repo.FetchMediaAssetsByIDs(context.Background(), ids)
}
