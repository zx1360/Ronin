package ai

// 画廊组合检索：支持文搜图/以图搜图语义打分、关键词/文件名结构化筛选，以及 auto 模式超时降级。

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/google/uuid"

	"monarch/internal/model"
	"monarch/internal/repository/ai_repo"
	"monarch/internal/repository/gallery_repo"
)

// 画廊检索模式：auto 在纯文本语义检索失败或超时后自动降级为关键词检索。
const (
	ModeAuto     = "auto"
	ModeSemantic = "semantic"
	ModeKeyword  = "keyword"
	ModeFilename = "filename"
)

const (
	keywordBoost       = 0.25
	smartSearchTimeout = 8 * time.Second
)

// SearchRequest 组合搜索请求。
type SearchRequest struct {
	Query              string
	Mode               string
	FilenameOnly       bool
	MediaID            string // 以库内媒体搜图
	ImagePath          string // 以外部图片搜图（服务端临时文件路径）
	TagIDs             []string
	IncludeDescendants bool
	PersonIDs          []string
	VLMTags            []string // 按 AI 标签筛选（与人工标签独立）
	IncludeDeleted     bool
	MimeType           string
	From, To           *time.Time
	SortBy             string
	SortOrder          string
	Limit              int
	Offset             int
	MinScore           float32
	SemanticLimit      int
}

// Search 执行组合搜索：语义（文搜图 / 以图搜图）与结构化条件（标签/人物/关键词）可任意组合。
func (e *Engine) Search(ctx context.Context, req SearchRequest) (*model.AiSearchResponse, error) {
	limit := req.Limit
	if limit <= 0 || limit > 200 {
		limit = 60
	}
	if req.Offset < 0 {
		req.Offset = 0
	}

	tagIDs, err := parseUUIDs(req.TagIDs)
	if err != nil {
		return nil, err
	}
	personIDs, err := parseUUIDs(req.PersonIDs)
	if err != nil {
		return nil, err
	}

	filters := ai_repo.SearchFilters{
		FilenameOnly:   req.FilenameOnly,
		TagIDs:         tagIDs,
		Descendants:    req.IncludeDescendants,
		PersonIDs:      personIDs,
		VLMTags:        normalizeTags(req.VLMTags),
		IncludeDeleted: req.IncludeDeleted,
		MimeType:       req.MimeType,
		From:           req.From,
		To:             req.To,
		SortBy:         req.SortBy,
		SortOrder:      req.SortOrder,
	}

	query := strings.TrimSpace(req.Query)
	mode := req.Mode
	if mode == "" {
		mode = ModeAuto
	}
	var useSemantic bool
	switch mode {
	case ModeSemantic:
		useSemantic = true
	case ModeKeyword, ModeFilename:
		useSemantic = false
	default:
		// auto：有文本/图片查询就走语义，否则退化为纯结构化筛选
		mode = ModeAuto
		useSemantic = query != "" || req.MediaID != "" || req.ImagePath != ""
	}

	if !useSemantic {
		return e.plainSearch(ctx, filters, query, mode, limit, req.Offset)
	}

	textOnly := req.MediaID == "" && req.ImagePath == ""
	smartText := mode == ModeAuto && textOnly
	semanticCtx := ctx
	if smartText {
		var cancel context.CancelFunc
		semanticCtx, cancel = context.WithTimeout(ctx, smartSearchTimeout)
		defer cancel()
	}

	vector, err := e.queryVector(semanticCtx, query, req.MediaID, req.ImagePath)
	if err == nil {
		result, searchErr := e.semanticSearch(semanticCtx, filters, query, req.MediaID, vector, limit, req.Offset, req.MinScore, req.SemanticLimit)
		if searchErr == nil || !smartText || semanticCtx.Err() == nil {
			return result, searchErr
		}
		err = searchErr
	}
	if ctxErr := ctx.Err(); ctxErr != nil {
		return nil, ctxErr
	}
	if !smartText {
		return nil, err
	}
	return e.plainSearch(ctx, filters, query, ModeKeyword, limit, req.Offset)
}

func (e *Engine) queryVector(ctx context.Context, query, mediaID, imagePath string) ([]float32, error) {
	embedModel := e.Config().EmbedModel
	if mediaID != "" {
		id, err := uuid.Parse(mediaID)
		if err != nil {
			return nil, fmt.Errorf("媒体 ID 非法: %s", mediaID)
		}
		row, err := ai_repo.GetEmbedding(id, "image", embedModel)
		if err != nil {
			return nil, err
		}
		if row != nil {
			return dequantizeBytes(row.Vec, row.Scale), nil
		}
		items, _, err := e.resolveItems(ctx, model.CapEmbed, []string{mediaID})
		if err != nil || len(items) == 0 {
			return nil, fmt.Errorf("该媒体尚未生成向量，可先对其执行 embed 处理")
		}
		imagePath = items[0].Path
	}

	sidecar, label, item := e.text, "文本", SidecarItem{ID: "query", Text: query}
	if imagePath != "" {
		sidecar, label, item = e.embed, "图片", SidecarItem{ID: "query", Path: imagePath}
	}
	results, err := sidecar.RunBatch(ctx, map[string]any{"model": embedModel}, []SidecarItem{item})
	if err != nil {
		return nil, err
	}
	if len(results) == 0 || !results[0].OK {
		return nil, fmt.Errorf("%s编码失败: %s", label, firstNonEmpty(resultError(results), "侧车无响应"))
	}
	var payload embedPayload
	if err := json.Unmarshal(results[0].Result, &payload); err != nil {
		return nil, fmt.Errorf("解析%s向量失败: %w", label, err)
	}
	return decodeQuantized(payload)
}

func resultError(results []BatchResult) string {
	if len(results) == 0 {
		return ""
	}
	return results[0].Error
}

func decodeQuantized(payload embedPayload) ([]float32, error) {
	raw, err := base64.StdEncoding.DecodeString(payload.Vec)
	if err != nil || len(raw) != payload.Dim {
		return nil, fmt.Errorf("向量数据非法（dim=%d len=%d）", payload.Dim, len(raw))
	}
	return dequantizeBytes(raw, payload.Scale), nil
}

// plainSearch 不做向量打分的结构化检索（关键词/文件名），SQL 分页，结果稳定。
func (e *Engine) plainSearch(ctx context.Context, filters ai_repo.SearchFilters, query, mode string, limit, offset int) (*model.AiSearchResponse, error) {
	source := "keyword"
	if mode == ModeFilename {
		filters.Filename = query
		source = "filename"
	} else {
		filters.Keyword = query
		mode = ModeKeyword
	}
	filters.Limit = limit
	filters.Offset = offset

	var ids []uuid.UUID
	var total int
	var sources map[uuid.UUID][]string
	var err error
	if filters.Keyword != "" || filters.Filename != "" {
		var page ai_repo.TextSearchPage
		page, err = ai_repo.SearchText(ctx, filters)
		ids, total, sources = page.IDs, page.Total, page.Sources
	} else {
		ids, total, err = ai_repo.SearchMediaIDs(ctx, filters)
	}
	if err != nil {
		return nil, err
	}
	hits, err := buildHits(ctx, ids, nil, []string{source})
	if err != nil {
		return nil, err
	}
	for i := range hits {
		hits[i].Source = append(hits[i].Source, sources[hits[i].ID]...)
	}
	return &model.AiSearchResponse{Hits: hits, Total: total, Mode: mode}, nil
}

// normalizeTags 清理筛选用的标签名：去空白、去空项、去重。
func normalizeTags(tags []string) []string {
	out := make([]string, 0, len(tags))
	seen := make(map[string]bool, len(tags))
	for _, tag := range tags {
		tag = strings.TrimSpace(tag)
		if tag == "" || seen[tag] {
			continue
		}
		seen[tag] = true
		out = append(out, tag)
	}
	return out
}

// semanticSearch 语义检索：结构化筛选出候选集，再用查询向量打分排序。
func (e *Engine) semanticSearch(ctx context.Context, filters ai_repo.SearchFilters, query, mediaID string,
	vector []float32, limit, offset int, minScore float32, semanticLimit int) (*model.AiSearchResponse, error) {

	// 1) 结构化候选集（不含关键词）
	candidateFilters := filters
	candidateFilters.Limit = -1
	candidateFilters.Offset = 0
	if filters.SortBy != "captured_at" {
		candidateFilters.SortBy = ""
	}
	candidateIDs, _, err := ai_repo.SearchMediaIDs(ctx, candidateFilters)
	if err != nil {
		return nil, err
	}
	if len(candidateIDs) == 0 {
		return &model.AiSearchResponse{Hits: []model.AiSearchHit{}, Total: 0, Mode: ModeSemantic}, nil
	}

	excluded, excludeErr := uuid.Parse(mediaID)
	allowed := make(map[uuid.UUID]bool, len(candidateIDs))
	for _, id := range candidateIDs {
		if excludeErr != nil || id != excluded {
			allowed[id] = true
		}
	}

	// 2) 向量精确扫描（仅统计候选集内的媒体）
	topK := len(candidateIDs)
	if semanticLimit > 0 {
		topK = min(topK, semanticLimit)
	}
	hits, err := e.index.SearchVector(ctx, vector, topK, func(id uuid.UUID) bool { return allowed[id] })
	if err != nil {
		return nil, err
	}

	scores := make(map[uuid.UUID]float32, len(hits))
	semanticMatched := make(map[uuid.UUID]bool, len(hits))
	ordered := make([]uuid.UUID, 0, len(hits))
	for _, hit := range hits {
		if hit.Score < minScore {
			continue
		}
		scores[hit.MediaID] = hit.Score
		semanticMatched[hit.MediaID] = true
		ordered = append(ordered, hit.MediaID)
	}

	// 3) 关键词命中额外加分（混合检索：既"像"又"含"的结果排更前）
	sources := map[uuid.UUID][]string{}
	if strings.TrimSpace(query) != "" {
		keywordFilters := filters
		keywordFilters.Keyword = query
		keywordFilters.Limit = -1
		keywordFilters.Offset = 0
		keywordFilters.SortBy = ""
		if keywordIDs, _, err := ai_repo.SearchMediaIDs(ctx, keywordFilters); err == nil {
			for _, id := range keywordIDs {
				if excludeErr == nil && id == excluded {
					continue
				}
				sources[id] = []string{"keyword"}
				if _, exists := scores[id]; exists {
					scores[id] += keywordBoost
					continue
				}
				scores[id] = keywordBoost
				ordered = append(ordered, id)
			}
		}
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}

	if filters.SortBy == "captured_at" {
		ordered = ordered[:0]
		for _, id := range candidateIDs {
			if _, matched := scores[id]; matched {
				ordered = append(ordered, id)
			}
		}
	} else {
		sort.Slice(ordered, func(i, j int) bool {
			if scores[ordered[i]] == scores[ordered[j]] {
				return bytes.Compare(ordered[i][:], ordered[j][:]) < 0
			}
			return scores[ordered[i]] > scores[ordered[j]]
		})
	}

	total := len(ordered)
	page := paginate(ordered, offset, limit)

	pageScores := make([]float32, len(page))
	for i, id := range page {
		pageScores[i] = scores[id]
	}
	hitList, err := buildHits(ctx, page, pageScores, nil)
	if err != nil {
		return nil, err
	}
	for i := range hitList {
		if semanticMatched[hitList[i].ID] {
			hitList[i].Source = append(hitList[i].Source, "semantic")
		}
		if extra, ok := sources[hitList[i].ID]; ok {
			hitList[i].Source = append(hitList[i].Source, extra...)
		}
	}

	return &model.AiSearchResponse{Hits: hitList, Total: total, Mode: ModeSemantic}, nil
}

func paginate(ids []uuid.UUID, offset, limit int) []uuid.UUID {
	if offset >= len(ids) {
		return nil
	}
	return ids[offset:min(offset+limit, len(ids))]
}

func buildHits(ctx context.Context, ids []uuid.UUID, scores []float32, sources []string) ([]model.AiSearchHit, error) {
	if len(ids) == 0 {
		return []model.AiSearchHit{}, nil
	}
	assets, err := gallery_repo.FetchMediaAssetsByIDs(ctx, ids)
	if err != nil {
		return nil, err
	}
	byID := make(map[uuid.UUID]model.MediaAsset, len(assets))
	for _, asset := range assets {
		byID[asset.ID] = asset
	}

	hits := make([]model.AiSearchHit, 0, len(ids))
	for i, id := range ids {
		asset, ok := byID[id]
		if !ok {
			continue
		}
		hit := model.AiSearchHit{MediaAsset: asset, Source: slices.Clone(sources)}
		if hit.Source == nil {
			hit.Source = []string{}
		}
		if i < len(scores) {
			hit.Score = float64(scores[i])
		}
		hits = append(hits, hit)
	}
	return hits, nil
}

// SimilarMedia 返回与指定媒体在视觉上最接近的其它未删除媒体。
func (e *Engine) SimilarMedia(ctx context.Context, mediaID uuid.UUID, limit int) (*model.AiSearchResponse, error) {
	if limit <= 0 || limit > 200 {
		limit = 60
	}
	candidateIDs, _, err := ai_repo.SearchMediaIDs(ctx, ai_repo.SearchFilters{Limit: -1})
	if err != nil {
		return nil, err
	}
	allowed := make(map[uuid.UUID]bool, len(candidateIDs))
	for _, id := range candidateIDs {
		if id != mediaID {
			allowed[id] = true
		}
	}
	hits, err := e.index.SimilarTo(ctx, mediaID, limit, func(id uuid.UUID) bool { return allowed[id] })
	if err != nil {
		return nil, err
	}

	ids := make([]uuid.UUID, 0, len(hits))
	scores := make([]float32, 0, len(hits))
	for _, hit := range hits {
		ids = append(ids, hit.MediaID)
		scores = append(scores, hit.Score)
	}
	list, err := buildHits(ctx, ids, scores, []string{"semantic"})
	if err != nil {
		return nil, err
	}
	return &model.AiSearchResponse{Hits: list, Total: len(list), Mode: ModeSemantic}, nil
}

// SearchByImagePath 使用本地图片文件路径做以图搜图（强制语义检索模式）。
func (e *Engine) SearchByImagePath(ctx context.Context, path string, req SearchRequest) (*model.AiSearchResponse, error) {
	req.ImagePath = path
	req.Mode = ModeSemantic
	return e.Search(ctx, req)
}
