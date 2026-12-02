package ai

// 基于感知哈希的近重复图检测：通过 5 段鸽巢分桶加速筛选，并按代表节点拆分为星形簇。

import (
	"bytes"
	"context"
	"sort"
	"time"

	"github.com/google/uuid"

	"monarch/internal/model"
	"monarch/internal/repository/ai_repo"
)

// EnsurePHashes 按需从数据库载入全部媒体的感知哈希到内存缓存。
func (ix *Index) EnsurePHashes() error {
	_ = ix.loadMu.Acquire(context.Background(), 1)
	defer ix.loadMu.Release(1)
	ix.mu.Lock()
	ix.lastUsed = time.Now()
	ready := ix.phashReady
	ix.mu.Unlock()
	if ready {
		return nil
	}

	hashes, err := ai_repo.LoadPHashes()
	if err != nil {
		return err
	}
	ix.mu.Lock()
	ix.phashes = hashes
	ix.phashReady = true
	ix.lastUsed = time.Now()
	ix.mu.Unlock()
	return nil
}

// EnsureIgnores 按需从数据库载入用户标记忽略去重的媒体 ID 集合。
func (ix *Index) EnsureIgnores() error {
	_ = ix.loadMu.Acquire(context.Background(), 1)
	defer ix.loadMu.Release(1)
	ix.mu.Lock()
	ix.lastUsed = time.Now()
	ready := ix.ignoresReady
	ix.mu.Unlock()
	if ready {
		return nil
	}

	ignores, err := ai_repo.LoadDuplicateIgnores()
	if err != nil {
		return err
	}
	ix.mu.Lock()
	ix.ignores = ignores
	ix.ignoresReady = true
	ix.lastUsed = time.Now()
	ix.mu.Unlock()
	return nil
}

// IgnoreCount 返回当前缓存中已忽略去重的媒体数量。
func (ix *Index) IgnoreCount() int {
	ix.mu.RLock()
	defer ix.mu.RUnlock()
	return len(ix.ignores)
}

// DuplicateGroups 用鸽巢分桶（5 段）找出汉明距离 ≤ maxDistance 的近重复分组。
func (ix *Index) DuplicateGroups(maxDistance, minGroupSize int) ([]model.DuplicateGroup, error) {
	if err := ix.EnsurePHashes(); err != nil {
		return nil, err
	}
	if err := ix.EnsureIgnores(); err != nil {
		return nil, err
	}
	if maxDistance <= 0 || maxDistance > 4 {
		maxDistance = 4
	}
	if minGroupSize < 2 {
		minGroupSize = 2
	}

	ix.mu.RLock()
	hashes := make(map[uuid.UUID]int64, len(ix.phashes))
	for id, h := range ix.phashes {
		if h == PHashUnavailable {
			continue
		}
		if _, ignored := ix.ignores[id]; ignored {
			continue
		}
		hashes[id] = h
	}
	ix.mu.RUnlock()

	const chunks = 5
	segmentBits := 64 / chunks
	buckets := make([]map[uint64][]uuid.UUID, chunks)
	for i := range buckets {
		buckets[i] = map[uint64][]uuid.UUID{}
	}
	for id, h := range hashes {
		for c := 0; c < chunks; c++ {
			seg := segment(h, c, segmentBits, chunks)
			buckets[c][seg] = append(buckets[c][seg], id)
		}
	}

	uf := newUnionFind()
	ids := make([]uuid.UUID, 0, len(hashes))
	for id := range hashes {
		uf.add(id)
		ids = append(ids, id)
	}

	seen := make(map[uuid.UUID]struct{})
	for id, h := range hashes {
		clear(seen)
		for c := 0; c < chunks; c++ {
			seg := segment(h, c, segmentBits, chunks)
			for _, other := range buckets[c][seg] {
				if bytes.Compare(id[:], other[:]) >= 0 {
					continue
				}
				if _, dup := seen[other]; dup {
					continue
				}
				seen[other] = struct{}{}
				if HammingDistance(h, hashes[other]) <= maxDistance {
					uf.union(id, other)
				}
			}
		}
	}

	grouped := map[uuid.UUID][]uuid.UUID{}
	for _, id := range ids {
		root := uf.find(id)
		grouped[root] = append(grouped[root], id)
	}

	// 按邻域最大的代表拆成星形簇，避免连通分量链式膨胀。
	var groups [][]uuid.UUID
	for _, members := range grouped {
		for _, cluster := range splitByRepresentative(members, hashes, maxDistance) {
			if len(cluster) >= minGroupSize {
				groups = append(groups, cluster)
			}
		}
	}
	sort.Slice(groups, func(i, j int) bool { return len(groups[i]) > len(groups[j]) })

	var all []uuid.UUID
	for _, g := range groups {
		all = append(all, g...)
	}
	assets, err := fetchAssets(all)
	if err != nil {
		return nil, err
	}
	files := make(map[uuid.UUID]string, len(assets))
	deleted := make(map[uuid.UUID]bool)
	for _, a := range assets {
		files[a.ID] = a.FilePath
		if a.IsDeleted {
			deleted[a.ID] = true
		}
	}

	result := make([]model.DuplicateGroup, 0, len(groups))
	for _, g := range groups {
		keptIDs := make([]uuid.UUID, 0, len(g))
		names := make([]string, 0, len(g))
		worst := 0
		for _, id := range g {
			filePath, exists := files[id]
			if !exists || deleted[id] {
				continue
			}
			for _, kept := range keptIDs {
				if d := HammingDistance(hashes[kept], hashes[id]); d > worst {
					worst = d
				}
			}
			keptIDs = append(keptIDs, id)
			names = append(names, filePath)
		}
		if len(keptIDs) < minGroupSize {
			continue
		}
		result = append(result, model.DuplicateGroup{
			Distance: worst,
			MediaIDs: keptIDs,
			Files:    names,
		})
	}
	return result, nil
}

func splitByRepresentative(members []uuid.UUID, hashes map[uuid.UUID]int64, maxDistance int) [][]uuid.UUID {
	if len(members) < 2 {
		return [][]uuid.UUID{members}
	}
	bestIndex, bestNeighbours := 0, -1
	for i, candidate := range members {
		count := 0
		for j, other := range members {
			if i != j && HammingDistance(hashes[candidate], hashes[other]) <= maxDistance {
				count++
			}
		}
		if count > bestNeighbours {
			bestNeighbours = count
			bestIndex = i
		}
	}

	representative := members[bestIndex]
	var cluster, rest []uuid.UUID
	cluster = append(cluster, representative)
	for i, member := range members {
		if i == bestIndex {
			continue
		}
		if HammingDistance(hashes[representative], hashes[member]) <= maxDistance {
			cluster = append(cluster, member)
		} else {
			rest = append(rest, member)
		}
	}
	if len(rest) == 0 {
		return [][]uuid.UUID{cluster}
	}
	return append([][]uuid.UUID{cluster}, splitByRepresentative(rest, hashes, maxDistance)...)
}

func segment(hash int64, c, segmentBits, chunks int) uint64 {
	shift := 64 - (c+1)*segmentBits
	mask := uint64(1)<<uint(segmentBits) - 1
	if c == chunks-1 {
		shift = 0
		mask = uint64(1)<<uint(64-c*segmentBits) - 1
	}
	return (uint64(hash) >> uint(shift)) & mask
}

type unionFind struct {
	parent map[uuid.UUID]uuid.UUID
}

func newUnionFind() *unionFind {
	return &unionFind{parent: map[uuid.UUID]uuid.UUID{}}
}

func (u *unionFind) add(id uuid.UUID) {
	if _, ok := u.parent[id]; !ok {
		u.parent[id] = id
	}
}

func (u *unionFind) find(id uuid.UUID) uuid.UUID {
	for u.parent[id] != id {
		u.parent[id] = u.parent[u.parent[id]]
		id = u.parent[id]
	}
	return id
}

func (u *unionFind) union(a, b uuid.UUID) {
	ra, rb := u.find(a), u.find(b)
	if ra != rb {
		u.parent[rb] = ra
	}
}
