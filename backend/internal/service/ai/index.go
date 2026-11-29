package ai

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

func NewIndex(model string) *Index {
	return &Index{
		model:   model,
		loadMu:  semaphore.NewWeighted(1),
		idPos:   map[uuid.UUID]int{},
		phashes: map[uuid.UUID]int64{},
		ignores: map[uuid.UUID]struct{}{},
	}
}

func (ix *Index) VectorCount() int {
	ix.mu.RLock()
	defer ix.mu.RUnlock()
	return len(ix.ids)
}

func (ix *Index) Loaded() bool {
	ix.mu.RLock()
	defer ix.mu.RUnlock()
	return ix.loaded
}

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

func (ix *Index) InvalidateIgnores() {
	ix.mu.Lock()
	ix.ignoresReady = false
	ix.mu.Unlock()
}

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

func (ix *Index) PutPHash(mediaID uuid.UUID, hash int64) {
	ix.mu.Lock()
	defer ix.mu.Unlock()
	if !ix.phashReady {
		return
	}
	ix.lastUsed = time.Now()
	ix.phashes[mediaID] = hash
}

type SimilarHit struct {
	MediaID uuid.UUID
	Score   float32
}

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

func (ix *Index) SimilarTo(ctx context.Context, mediaID uuid.UUID, topK int) ([]SimilarHit, error) {
	row, err := ai_repo.GetEmbedding(mediaID, "image", ix.model)
	if err != nil || row == nil {
		return nil, err
	}
	query := dequantizeBytes(row.Vec, row.Scale)
	return ix.SearchVector(ctx, query, topK, func(id uuid.UUID) bool { return id != mediaID })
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
