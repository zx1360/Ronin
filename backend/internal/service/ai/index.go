package ai

// int8 量化图像向量与感知哈希的内存索引，支持按需载入、增量更新、并行精确扫描与空闲释放。

import (
	"bytes"
	"cmp"
	"context"
	"log"
	"runtime"
	"slices"
	"sync"
	"time"

	"github.com/google/uuid"
	"golang.org/x/sync/semaphore"

	"monarch/internal/repository/ai_repo"
)

const vectorStaleCheck = 30 * time.Second

// Index 向量与感知哈希的内存索引（按需载入 embeddings，空闲时由 reapLoop 回收）。
type Index struct {
	model  string
	// 从数据库载入向量期间，其他调用可通过 context 取消对加载锁的等待。
	// 需要两把锁时，先获取 loadMu，再获取 mu。
	loadMu *semaphore.Weighted

	mu           sync.RWMutex
	ids          []uuid.UUID
	idPos        map[uuid.UUID]int
	vecs         []int8
	scales       []float32
	dim          int
	loaded       bool
	lastCheck    time.Time
	lastUsed     time.Time
	phashes      map[uuid.UUID]int64
	phashReady   bool
	ignores      map[uuid.UUID]struct{}
	ignoresReady bool
}

// NewIndex 为指定向量模型创建空的内存索引（首次检索时按需从数据库载入）。
func NewIndex(model string) *Index {
	return &Index{
		model:   model,
		loadMu:  semaphore.NewWeighted(1),
		idPos:   map[uuid.UUID]int{},
		phashes: map[uuid.UUID]int64{},
		ignores: map[uuid.UUID]struct{}{},
	}
}

// VectorCount 返回当前内存索引中的图像向量条数。
func (ix *Index) VectorCount() int {
	ix.mu.RLock()
	defer ix.mu.RUnlock()
	return len(ix.ids)
}

// Loaded 报告图像向量索引当前是否已载入内存。
func (ix *Index) Loaded() bool {
	ix.mu.RLock()
	defer ix.mu.RUnlock()
	return ix.loaded
}

// Invalidate 立即清空内存中的向量、pHash 与去重忽略集合缓存。
func (ix *Index) Invalidate() {
	ix.mu.Lock()
	ix.clearLocked()
	ix.mu.Unlock()
}

func (ix *Index) clearLocked() {
	ix.loaded = false
	ix.phashReady = false
	ix.ignoresReady = false
	ix.ids, ix.idPos, ix.vecs, ix.scales = nil, nil, nil, nil
	ix.phashes, ix.ignores = nil, nil
	ix.dim = 0
}

// ReleaseIdle 在空闲时长达到 timeout 时释放内存缓存；若确实释放了数据返回 true 供调用方归还 OS 内存。
func (ix *Index) ReleaseIdle(timeout time.Duration) bool {
	ix.mu.Lock()
	defer ix.mu.Unlock()
	if timeout <= 0 || ix.lastUsed.IsZero() || time.Since(ix.lastUsed) < timeout {
		return false
	}
	hadCache := len(ix.vecs) > 0 || len(ix.phashes) > 0 || len(ix.ignores) > 0
	ix.clearLocked()
	ix.lastUsed = time.Time{}
	return hadCache
}

// InvalidateIgnores 标记疑似重复忽略集合失效，使下次扫描重新从数据库加载。
func (ix *Index) InvalidateIgnores() {
	ix.mu.Lock()
	ix.ignoresReady = false
	ix.mu.Unlock()
}

// EnsureLoaded 确保图像向量已载入并与数据库行数保持一致（超过 30 秒间隔才复查行数）。
func (ix *Index) EnsureLoaded(ctx context.Context) error {
	if err := ix.loadMu.Acquire(ctx, 1); err != nil {
		return err
	}
	defer ix.loadMu.Release(1)
	ix.mu.Lock()
	ix.lastUsed = time.Now()
	loaded := ix.loaded
	fresh := time.Since(ix.lastCheck) < vectorStaleCheck
	ix.mu.Unlock()
	if loaded && fresh {
		return nil
	}

	if loaded {
		count, err := ai_repo.EmbeddingCount(ctx, "image", ix.model)
		if err != nil {
			return err
		}
		ix.mu.Lock()
		ix.lastCheck = time.Now()
		unchanged := count == len(ix.ids)
		ix.mu.Unlock()
		if unchanged {
			return nil
		}
	}
	return ix.reload(ctx)
}

// Reload 强制从数据库重新载入全部图像向量。
func (ix *Index) Reload(ctx context.Context) error {
	if err := ix.loadMu.Acquire(ctx, 1); err != nil {
		return err
	}
	defer ix.loadMu.Release(1)
	return ix.reload(ctx)
}

func (ix *Index) reload(ctx context.Context) error {
	rows, err := ai_repo.LoadEmbeddings(ctx, "image", ix.model)
	if err != nil {
		return err
	}

	ids := make([]uuid.UUID, 0, len(rows))
	idPos := make(map[uuid.UUID]int, len(rows))
	var vecs []int8
	scales := make([]float32, 0, len(rows))
	dim := 0

	for _, row := range rows {
		if err := ctx.Err(); err != nil {
			return err
		}
		if row.Dim <= 0 || len(row.Vec) != row.Dim {
			continue
		}
		if dim == 0 {
			dim = row.Dim
			vecs = make([]int8, 0, len(rows)*dim)
		}
		if row.Dim != dim {
			continue
		}
		idPos[row.MediaID] = len(ids)
		ids = append(ids, row.MediaID)
		for _, b := range row.Vec {
			vecs = append(vecs, int8(b))
		}
		scales = append(scales, row.Scale)
	}

	ix.mu.Lock()
	ix.ids, ix.idPos, ix.vecs, ix.scales = ids, idPos, vecs, scales
	ix.dim = dim
	ix.loaded = true
	ix.lastCheck = time.Now()
	ix.lastUsed = ix.lastCheck
	ix.mu.Unlock()

	log.Printf("[AI] 向量索引已载入: %d 条 × %d 维", len(ids), dim)
	return nil
}

// PutVector 在索引已载入且维度一致时增量写入或更新单条量化向量；否则标记失效待下次重载。
func (ix *Index) PutVector(mediaID uuid.UUID, dim int, scale float32, vec []byte) {
	ix.mu.Lock()
	defer ix.mu.Unlock()

	if !ix.loaded || dim != ix.dim || len(vec) != dim {
		ix.loaded = false
		return
	}
	ix.lastUsed = time.Now()
	if i, ok := ix.idPos[mediaID]; ok {
		copy(ix.vecs[i*dim:(i+1)*dim], bytesToInt8(vec))
		ix.scales[i] = scale
		return
	}
	if ix.idPos == nil {
		ix.idPos = make(map[uuid.UUID]int, len(ix.ids)+1)
	}
	ix.idPos[mediaID] = len(ix.ids)
	ix.ids = append(ix.ids, mediaID)
	ix.vecs = append(ix.vecs, bytesToInt8(vec)...)
	ix.scales = append(ix.scales, scale)
}

// PutPHash 在 pHash 缓存已就绪时增量更新单条感知哈希。
func (ix *Index) PutPHash(mediaID uuid.UUID, hash int64) {
	ix.mu.Lock()
	defer ix.mu.Unlock()
	if !ix.phashReady {
		return
	}
	ix.lastUsed = time.Now()
	ix.phashes[mediaID] = hash
}

// SimilarHit 表示向量检索的单条命中及其相似度得分。
type SimilarHit struct {
	MediaID uuid.UUID
	Score   float32
}

// SearchVector 对通过 allow 过滤的量化图像向量执行并行精确点积扫描，返回按得分降序的前 topK 条命中。
func (ix *Index) SearchVector(ctx context.Context, query []float32, topK int, allow func(uuid.UUID) bool) ([]SimilarHit, error) {
	if topK <= 0 {
		return nil, nil
	}
	if err := ix.EnsureLoaded(ctx); err != nil {
		return nil, err
	}

	ix.mu.RLock()
	ids, vecs, scales, dim := ix.ids, ix.vecs, ix.scales, ix.dim
	if dim == 0 || len(query) != dim || len(ids) == 0 {
		ix.mu.RUnlock()
		return nil, nil
	}

	order := make([]int, 0, len(ids))
	for i, id := range ids {
		if allow == nil || allow(id) {
			order = append(order, i)
		}
	}
	hits := make([]SimilarHit, len(order))
	parallelFor(len(order), func(start, end int) {
		for pos := start; pos < end; pos++ {
			if ctx.Err() != nil {
				return
			}
			i := order[pos]
			base := i * dim
			var dot float32
			for j := 0; j < dim; j++ {
				dot += query[j] * float32(vecs[base+j])
			}
			hits[pos] = SimilarHit{MediaID: ids[i], Score: dot * scales[i]}
		}
	})
	ix.mu.RUnlock()
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	slices.SortFunc(hits, func(a, b SimilarHit) int {
		if a.Score == b.Score {
			return bytes.Compare(a.MediaID[:], b.MediaID[:])
		}
		return cmp.Compare(b.Score, a.Score)
	})
	return hits[:min(topK, len(hits))], nil
}

// SimilarTo 读取指定媒体的图像向量并在索引中检索除自身外最相似的前 topK 条媒体；allow 为空时不过滤其余条目。
func (ix *Index) SimilarTo(ctx context.Context, mediaID uuid.UUID, topK int, allow func(uuid.UUID) bool) ([]SimilarHit, error) {
	row, err := ai_repo.GetEmbedding(mediaID, "image", ix.model)
	if err != nil || row == nil {
		return nil, err
	}
	query := dequantizeBytes(row.Vec, row.Scale)
	return ix.SearchVector(ctx, query, topK, func(id uuid.UUID) bool {
		return id != mediaID && (allow == nil || allow(id))
	})
}

func dequantizeBytes(raw []byte, scale float32) []float32 {
	out := make([]float32, len(raw))
	for i, b := range raw {
		out[i] = float32(int8(b)) * scale
	}
	return out
}

func bytesToInt8(raw []byte) []int8 {
	out := make([]int8, len(raw))
	for i, b := range raw {
		out[i] = int8(b)
	}
	return out
}

func parallelFor(n int, fn func(start, end int)) {
	workers := min(runtime.NumCPU(), 8)
	if n < 4096 || workers <= 1 {
		fn(0, n)
		return
	}

	chunk := (n + workers - 1) / workers
	var wg sync.WaitGroup
	for w := 0; w < workers; w++ {
		start := w * chunk
		end := min(start+chunk, n)
		if start >= end {
			break
		}
		wg.Add(1)
		go func(s, e int) {
			defer wg.Done()
			fn(s, e)
		}(start, end)
	}
	wg.Wait()
}
