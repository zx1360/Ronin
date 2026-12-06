package ai

// 人脸向量增量归并与人物重聚类：基于质量加权质心、安全边距及同图互斥约束。

import (
	"bytes"
	"context"
	"math"
	"sort"
	"sync"
	"time"

	"github.com/google/uuid"

	"monarch/internal/repository/ai_repo"
)

// 人脸归并默认阈值：匹配所需的余弦相似度下限，以及新建人物的最少人脸数。
const (
	DefaultFaceThreshold float32 = 0.45
	MinPersonFaces               = 2
	faceMatchMargin      float32 = 0.04
)

type centroid struct {
	sum   []float32
	norm  float32
	media map[uuid.UUID]struct{}
}

func (c *centroid) add(face ai_repo.FaceEmbedding) {
	if c.sum == nil {
		c.sum = make([]float32, len(face.Vector))
		c.media = make(map[uuid.UUID]struct{})
	}
	if len(face.Vector) != len(c.sum) {
		return
	}
	weight := float32(max(0.2, min(face.Quality, 1)))
	var squared float64
	for i, value := range face.Vector {
		c.sum[i] += value * weight
		squared += float64(c.sum[i]) * float64(c.sum[i])
	}
	c.norm = float32(math.Sqrt(squared))
	c.media[face.MediaID] = struct{}{}
}

// Clusterer 维护人物质心内存缓存，负责新检测人脸的增量归并与全量/未归类重聚类。
type Clusterer struct {
	mu        sync.Mutex
	centroids map[uuid.UUID]*centroid
	lastUsed  time.Time
}

// NewClusterer 创建人脸聚类器（首次归并时按需从数据库载入已归类人物质心）。
func NewClusterer() *Clusterer { return &Clusterer{} }

// Invalidate 清空内存中的人物质心缓存，下次归并前重新从数据库载入。
func (c *Clusterer) Invalidate() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.centroids = nil
}

// ReleaseIdle 在质心缓存空闲超过 timeout 且未被占用时释放内存，实际释放时返回 true。
func (c *Clusterer) ReleaseIdle(timeout time.Duration) bool {
	if !c.mu.TryLock() {
		return false
	}
	defer c.mu.Unlock()
	if c.centroids == nil || time.Since(c.lastUsed) < timeout {
		return false
	}
	c.centroids = nil
	return true
}

func (c *Clusterer) loadLocked(ctx context.Context) error {
	if c.centroids != nil {
		return nil
	}
	faces, err := ai_repo.LoadFaceEmbeddings(ctx, new(true))
	if err != nil {
		return err
	}
	c.centroids = make(map[uuid.UUID]*centroid)
	for _, face := range faces {
		person := *face.PersonID
		if c.centroids[person] == nil {
			c.centroids[person] = &centroid{}
		}
		c.centroids[person].add(face)
	}
	return nil
}

// AssignResult 汇总一次人脸聚类中已归入现有人物、新建人物及保持待归类的数量。
type AssignResult struct {
	Assigned  int
	NewPerson int
	Pending   int
}

// AssignIncremental 将新检测的人脸尝试归入现有人物（不创建新人物，未达阈值者留作待归类）。
func (c *Clusterer) AssignIncremental(ctx context.Context, faces []ai_repo.FaceEmbedding) error {
	if len(faces) == 0 {
		return nil
	}
	_, err := c.placeFaces(ctx, faces, nil)
	return err
}

// Recluster 执行人物重聚类；reset 为 true 时清空已有分组从头聚类，否则仅聚类未归类人脸。
func (c *Clusterer) Recluster(ctx context.Context, reset bool) (*AssignResult, error) {
	return c.placeFaces(ctx, nil, &reset)
}

// 调用方持有 clusterRun。mu 持有到 SQLite 写事务结束，使质心缓存与写入结果一致。
// 需要失效质心缓存时，先结束写事务，再获取 mu。
func (c *Clusterer) placeFaces(ctx context.Context, faces []ai_repo.FaceEmbedding, resetGroups *bool) (_ *AssignResult, err error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	defer func() {
		c.lastUsed = time.Now()
		if err != nil {
			c.centroids = nil
		}
	}()

	reset := resetGroups != nil && *resetGroups
	if reset {
		c.centroids = make(map[uuid.UUID]*centroid)
	} else if err := c.loadLocked(ctx); err != nil {
		return nil, err
	}
	if resetGroups != nil {
		var assigned *bool
		if !reset {
			assigned = new(false)
		}
		faces, err = ai_repo.LoadFaceEmbeddings(ctx, assigned)
		if err != nil {
			return nil, err
		}
	}
	sort.Slice(faces, func(i, j int) bool {
		if faces[i].Quality == faces[j].Quality {
			return bytes.Compare(faces[i].ID[:], faces[j].ID[:]) < 0
		}
		return faces[i].Quality > faces[j].Quality
	})

	byPerson := make(map[uuid.UUID][]uuid.UUID)
	candidates := make(map[uuid.UUID]*centroid)
	byCandidate := make(map[uuid.UUID][]uuid.UUID)
	result := &AssignResult{}
	for _, face := range faces {
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		person, score := nearestFace(face, c.centroids)
		if person != uuid.Nil {
			c.centroids[person].add(face)
			byPerson[person] = append(byPerson[person], face.ID)
			result.Assigned++
			continue
		}
		if resetGroups == nil || score >= DefaultFaceThreshold {
			result.Pending++
			continue
		}
		candidate, _ := nearestFace(face, candidates)
		if candidate == uuid.Nil {
			candidate = face.ID
			candidates[candidate] = &centroid{}
		}
		candidates[candidate].add(face)
		byCandidate[candidate] = append(byCandidate[candidate], face.ID)
	}

	groups := make([]ai_repo.FaceGroup, 0, len(byPerson))
	for id, ids := range byPerson {
		groups = append(groups, ai_repo.FaceGroup{PersonID: id, FaceIDs: ids})
	}
	for candidate, ids := range byCandidate {
		if len(ids) < MinPersonFaces {
			result.Pending += len(ids)
			continue
		}
		person := uuid.New()
		groups = append(groups, ai_repo.FaceGroup{PersonID: person, FaceIDs: ids, New: true})
		c.centroids[person] = candidates[candidate]
		result.NewPerson++
		result.Assigned += len(ids)
	}
	if err := ai_repo.ApplyFaceGroups(ctx, groups, reset); err != nil {
		return nil, err
	}
	return result, nil
}

func nearestFace(face ai_repo.FaceEmbedding, centers map[uuid.UUID]*centroid) (uuid.UUID, float32) {
	best, second := float32(-1), float32(-1)
	var winner uuid.UUID
	for id, center := range centers {
		if _, occupied := center.media[face.MediaID]; occupied || center.norm == 0 {
			continue
		}
		if len(center.sum) != len(face.Vector) {
			continue
		}
		score := cosine(face.Vector, center.sum) / center.norm
		if score > best {
			second, best, winner = best, score, id
		} else if score > second {
			second = score
		}
	}
	if best < DefaultFaceThreshold || best-second < faceMatchMargin {
		return uuid.Nil, best
	}
	return winner, best
}

// cosine 计算两个向量的点积；假定输入已 L2 归一化（或由调用方再除以质心模长）以等价余弦相似度，维度不一致返回 -1。
func cosine(a, b []float32) float32 {
	if len(a) != len(b) {
		return -1
	}
	var dot float32
	for i := range a {
		dot += a[i] * b[i]
	}
	return dot
}

// ClusterState 描述人脸聚类器的阈值参数与质心缓存加载状态。
type ClusterState struct {
	Persons     int     `json:"persons"`
	Threshold   float32 `json:"threshold"`
	MinGroup    int     `json:"min_group_faces"`
	CentroidsOK bool    `json:"centroids_loaded"`
}

// State 返回人脸聚类器的当前状态快照。
func (c *Clusterer) State() ClusterState {
	c.mu.Lock()
	defer c.mu.Unlock()
	return ClusterState{
		Persons: len(c.centroids), Threshold: DefaultFaceThreshold,
		MinGroup: MinPersonFaces, CentroidsOK: c.centroids != nil,
	}
}

// faceQuality 由检测分与人脸大小估算质量。
func faceQuality(detScore float64, box []float32) float64 {
	if len(box) < 4 {
		return detScore
	}
	w := math.Abs(float64(box[2] - box[0]))
	h := math.Abs(float64(box[3] - box[1]))
	return detScore * math.Min(1, math.Sqrt(w*h)*2)
}
