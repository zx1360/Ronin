// Package pipeline 实现画廊媒体的摄入（ingest）与删除/编辑执行（execute）流水线。
package pipeline

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"

	"github.com/google/uuid"

	"monarch/gizmos/internal/gallery/model"
	"monarch/gizmos/internal/gallery/processor"
	"monarch/gizmos/internal/gallery/repository"
	"monarch/gizmos/internal/gallery/scanner"
	"monarch/internal/galleryfs"
	"monarch/internal/service/db"
)

// Config 定义流水线的目录布局、并发度与批量入库大小。
type Config struct {
	RawDir      string
	MediaDir    string
	ThumbsDir   string
	PreviewDir  string
	AIDir       string
	DeletedDir  string
	Concurrency int
	BatchSize   int
}

// Pipeline 串联扫描、派生图处理与数据库写入，负责摄入与执行阶段编排。
type Pipeline struct {
	config     Config
	scanner    *scanner.Scanner
	processor  *processor.Processor
	repository *repository.Repository
}

// Stats 汇总一次流水线运行的文件处理统计。
type Stats struct {
	TotalFiles     int64
	ProcessedFiles int64
	DuplicateFiles int64
	FailedFiles    int64
	DeletedFiles   int64
	EditedFiles    int64
}

// NewPipeline 创建流水线并填充默认的并发度、批大小及 AI 派生图目录。
func NewPipeline(config Config) *Pipeline {
	if config.Concurrency <= 0 {
		config.Concurrency = 4
	}
	if config.BatchSize <= 0 {
		config.BatchSize = 50
	}
	if config.AIDir == "" && config.MediaDir != "" {
		config.AIDir = filepath.Join(filepath.Dir(config.MediaDir), galleryfs.AI)
	}

	return &Pipeline{
		config:     config,
		scanner:    scanner.NewScanner(config.RawDir),
		processor:  processor.NewProcessor(config.ThumbsDir, config.PreviewDir),
		repository: repository.NewRepository(),
	}
}

// RunExecution 先执行软删除归档与删库，再应用待处理编辑并更新派生图；pruneMissing 允许清理原件缺失的已删除记录。
func (p *Pipeline) RunExecution(ctx context.Context, pruneMissing bool) (stats *Stats, err error) {
	log.Println("========== 开始执行流水线 ==========")

	stats = &Stats{}
	dirs := make(touchedDirs)

	if err := os.MkdirAll(p.config.DeletedDir, 0755); err != nil {
		return nil, fmt.Errorf("创建删除目录失败: %w", err)
	}

	// 删除阶段。先将软删除资产及同组捆绑成员移入回收目录，再统一删库；删库失败时由 defer 恢复原件。
	log.Println("--- Phase A: 处理删除 ---")

	dbCtx, cancel := db.GetLongCtx()
	defer cancel()

	deletedAssets, err := p.repository.GetDeletedAssets(dbCtx)
	if err != nil {
		return nil, fmt.Errorf("获取删除资产失败: %w", err)
	}

	log.Printf("找到 %d 个待删除的资产", len(deletedAssets))

	var deleting []*model.MediaAsset
	deleteCommitted := false
	defer func() {
		if !deleteCommitted && err != nil {
			err = errors.Join(err, p.restoreDeletedAssets(deleting))
		}
	}()
	moved := make(map[uuid.UUID]bool)
	leadIDs := make([]uuid.UUID, len(deletedAssets))
	for i, asset := range deletedAssets {
		leadIDs[i] = asset.ID
	}
	groupedByLead, err := p.repository.GetGroupedAssetsByLeads(dbCtx, leadIDs)
	if err != nil {
		return stats, fmt.Errorf("批量获取捆绑资产失败: %w", err)
	}

	for _, asset := range deletedAssets {
		select {
		case <-ctx.Done():
			return stats, ctx.Err()
		default:
		}

		// 将 lead 与其捆绑成员视为原子单元：任一成员移动失败时立即恢复本组已移动文件，避免部分删除。
		groupBatch := make([]*model.MediaAsset, 0, len(groupedByLead[asset.ID])+1)
		groupOK := true
		for _, grouped := range groupedByLead[asset.ID] {
			if moved[grouped.ID] {
				continue
			}
			if err := p.moveAssetToDeleted(grouped, pruneMissing); err != nil {
				log.Printf("移动资产文件失败 [%s]: %v", grouped.ID, err)
				stats.FailedFiles++
				groupOK = false
				break
			}
			groupBatch = append(groupBatch, grouped)
		}
		if groupOK && !moved[asset.ID] {
			if err := p.moveAssetToDeleted(asset, pruneMissing); err != nil {
				log.Printf("移动资产文件失败 [%s]: %v", asset.ID, err)
				stats.FailedFiles++
				groupOK = false
			} else {
				groupBatch = append(groupBatch, asset)
			}
		}
		if !groupOK {
			if restoreErr := p.restoreDeletedAssets(groupBatch); restoreErr != nil {
				log.Printf("回滚部分移动的捆绑资产失败 [%s]: %v", asset.ID, restoreErr)
			}
			continue
		}
		for _, item := range groupBatch {
			moved[item.ID] = true
			deleting = append(deleting, item)
		}
	}

	if err := p.repository.BatchDeleteAssetRecords(dbCtx, deleting); err != nil {
		return stats, fmt.Errorf("删除数据库记录失败，可重试: %w", err)
	}
	deleteCommitted = true
	stats.DeletedFiles = int64(len(deleting))
	for _, asset := range deleting {
		if rel, ok := galleryfs.RelativePath(asset.FilePath); ok {
			dirs.add(p.config.MediaDir, rel)
		}
		p.removeDerivedFiles(asset, dirs)
		p.removeAIDerived(asset, dirs)
	}

	// 编辑阶段。逐个处理仍存活且带有 edit_params 的资产；单项失败计入错误数，不阻断其余项。
	log.Println("--- Phase B: 处理编辑 ---")

	editedAssets, err := p.repository.GetEditedAssets(dbCtx)
	if err != nil {
		return stats, fmt.Errorf("获取编辑资产失败: %w", err)
	} else {
		log.Printf("找到 %d 个待编辑的资产", len(editedAssets))

		for _, asset := range editedAssets {
			select {
			case <-ctx.Done():
				return stats, ctx.Err()
			default:
			}

			if err := p.processEditedAsset(ctx, asset, dirs); err != nil {
				log.Printf("处理编辑资产失败 [%s]: %v", asset.ID, err)
				atomic.AddInt64(&stats.FailedFiles, 1)
			} else {
				atomic.AddInt64(&stats.EditedFiles, 1)
				log.Printf("编辑处理完成: %s", asset.FilePath)
			}
		}
	}

	dirs.prune()
	if stats.FailedFiles > 0 {
		return stats, fmt.Errorf("%d 项未能完成，请查看任务日志", stats.FailedFiles)
	}

	log.Println("========== 执行流水线完成 ==========")
	log.Printf("删除文件数: %d", stats.DeletedFiles)
	log.Printf("编辑文件数: %d", stats.EditedFiles)

	return stats, nil
}

func (p *Pipeline) processEditedAsset(ctx context.Context, asset *model.MediaAsset, dirs touchedDirs) (err error) {
	if asset.EditParams == nil {
		return fmt.Errorf("编辑参数为空")
	}

	log.Printf("处理编辑: %s (edit_params=%s)", asset.FilePath, *asset.EditParams)

	var editType struct {
		Type string `json:"type"`
	}
	if err := json.Unmarshal([]byte(*asset.EditParams), &editType); err != nil {
		return fmt.Errorf("解析编辑类型失败: %w", err)
	}

	relative, ok := galleryfs.RelativePath(asset.FilePath)
	if !ok {
		return fmt.Errorf("原件路径无效: %q", asset.FilePath)
	}
	srcPath := filepath.Join(p.config.MediaDir, relative)

	ext := filepath.Ext(asset.FilePath)
	tmpPath := filepath.Join(os.TempDir(), fmt.Sprintf("gallery_edit_%s%s", asset.ID.String(), ext))
	defer os.Remove(tmpPath)

	var editErr error
	switch editType.Type {
	case "image":
		editErr = processor.ApplyImageEdit(srcPath, tmpPath, *asset.EditParams)
	case "video":
		editErr = processor.ApplyVideoEdit(ctx, srcPath, tmpPath, *asset.EditParams)
	default:
		return fmt.Errorf("未知编辑类型: %s", editType.Type)
	}

	// 无操作编辑（如旋转 0°+全幅裁切、剪辑全片）：不搬移文件，仅清除 edit_params
	if errors.Is(editErr, processor.ErrNoOp) {
		log.Printf("编辑参数为无操作，清除 edit_params: %s", asset.FilePath)
		dbCtx, dbCancel := db.GetDefaultCtx()
		defer dbCancel()
		if err := p.repository.ClearEditParams(dbCtx, asset); err != nil {
			return fmt.Errorf("清除 edit_params 失败: %w", err)
		}
		return nil
	}
	if editErr != nil {
		return fmt.Errorf("%s 编辑失败: %w", editType.Type, editErr)
	}

	yearMonth := filepath.Dir(asset.FilePath)
	if yearMonth == "." {
		yearMonth = "unknown"
	}
	trashDir := filepath.Join(p.config.DeletedDir, "trash", yearMonth)
	if err := os.MkdirAll(trashDir, 0755); err != nil {
		return fmt.Errorf("创建 trash 目录失败: %w", err)
	}
	originalFileName := filepath.Base(asset.FilePath)
	trashFileName := generateUniqueFileName(trashDir, originalFileName)
	trashPath := filepath.Join(trashDir, trashFileName)
	if err := moveFile(srcPath, trashPath); err != nil {
		return fmt.Errorf("移动原文件到 trash 失败: %w", err)
	}
	log.Printf("原文件已移入 trash: %s", trashPath)
	original := *asset
	defer func() {
		if err == nil {
			return
		}
		*asset = original
		if restoreErr := copyFileData(trashPath, srcPath); restoreErr != nil {
			err = errors.Join(err, fmt.Errorf("原文件恢复失败，备份在 %s: %w", trashPath, restoreErr))
			return
		}
		var thumb, preview string
		if asset.ThumbPath != nil {
			thumb = filepath.Join(p.config.ThumbsDir, *asset.ThumbPath)
		}
		if asset.PreviewPath != nil {
			preview = filepath.Join(p.config.PreviewDir, *asset.PreviewPath)
		}
		restoreErr := processor.Generate(srcPath, thumb, preview, processor.GenerateRequest{
			NeedThumb: thumb != "", NeedPreview: preview != "",
		}, galleryfs.IsVideoExt(ext), strings.EqualFold(ext, ".gif"))
		if restoreErr != nil {
			err = errors.Join(err, fmt.Errorf("原图已恢复，派生图重建失败: %w", restoreErr))
		}
	}()

	// 将编辑后的文件复制到原路径（不使用 moveFile 避免跨盘/句柄锁定问题）
	if err := copyFileData(tmpPath, srcPath); err != nil {
		return fmt.Errorf("新文件写回失败: %w", err)
	}
	newHash, err := galleryfs.HashFile(srcPath)
	if err != nil {
		return fmt.Errorf("计算新 hash 失败: %w", err)
	}

	newInfo, err := os.Stat(srcPath)
	if err != nil {
		return fmt.Errorf("获取新文件信息失败: %w", err)
	}
	newSize := newInfo.Size()

	baseName := filepath.Base(asset.FilePath)
	extLower := strings.ToLower(filepath.Ext(baseName))
	newMime := galleryfs.MimeTypeForExt(extLower)

	p.removeDerivedFiles(asset, dirs)

	fileInfo := &model.FileInfo{
		FileName:   baseName,
		Extension:  extLower,
		IsVideo:    galleryfs.IsVideoExt(extLower),
		IsAnimated: galleryfs.IsAnimatedExt(extLower),
	}
	processResult, err := p.processor.Process(fileInfo, srcPath, yearMonth)
	if err != nil {
		return fmt.Errorf("重建缩略图/预览图失败: %w", err)
	}
	log.Printf("派生图已重建: thumb=%s preview=%s", processResult.ThumbPath, processResult.PreviewPath)

	now := time.Now()
	asset.UpdatedAt = now
	asset.Hash = newHash
	asset.SizeBytes = newSize
	asset.MimeType = &newMime
	if processResult.ThumbPath != "" {
		asset.ThumbPath = strPtr(processResult.ThumbPath)
	}
	if processResult.PreviewPath != "" {
		asset.PreviewPath = strPtr(processResult.PreviewPath)
	}

	dbCtx, dbCancel := db.GetDefaultCtx()
	defer dbCancel()

	if err := p.repository.UpdateAssetAfterEdit(dbCtx, asset, &original); err != nil {
		return fmt.Errorf("更新数据库失败: %w", err)
	}
	p.removeAIDerived(&original, dirs)

	return nil
}

// moveAssetToDeleted 先保留派生图，数据库删除成功后再清理。
func (p *Pipeline) moveAssetToDeleted(asset *model.MediaAsset, pruneMissing bool) error {
	relative, ok := galleryfs.RelativePath(asset.FilePath)
	if !ok {
		return fmt.Errorf("原件路径无效: %q", asset.FilePath)
	}
	yearMonth := filepath.Dir(relative)
	if yearMonth == "." {
		yearMonth = "unknown"
	}

	// 路径含资产 ID，中断后可确认原件已进入回收目录。
	trashDir := filepath.Join(p.config.DeletedDir, "trash", yearMonth, asset.ID.String())
	srcMedia := filepath.Join(p.config.MediaDir, relative)
	dstMedia := filepath.Join(trashDir, filepath.Base(relative))
	if info, err := os.Stat(srcMedia); errors.Is(err, os.ErrNotExist) {
		trashed, err := os.Stat(dstMedia)
		switch {
		case err == nil && trashed.Mode().IsRegular():
		case errors.Is(err, os.ErrNotExist) && pruneMissing:
			log.Printf("按显式选项清理缺失原件记录: %q", relative)
		default:
			return fmt.Errorf("找不到原件或对应回收文件: %q", relative)
		}
	} else {
		if err != nil || !info.Mode().IsRegular() {
			return fmt.Errorf("原件不可用: %q (%v)", relative, err)
		}
		if err := os.MkdirAll(trashDir, 0755); err != nil {
			return fmt.Errorf("创建回收目录失败: %w", err)
		}
		if err := moveFile(srcMedia, dstMedia); err != nil {
			return fmt.Errorf("移动原件失败: %w", err)
		}
	}

	return nil
}

func (p *Pipeline) restoreDeletedAssets(assets []*model.MediaAsset) (err error) {
	for _, asset := range assets {
		relative, ok := galleryfs.RelativePath(asset.FilePath)
		if !ok {
			continue
		}
		src := filepath.Join(p.config.MediaDir, relative)
		if _, statErr := os.Stat(src); !errors.Is(statErr, os.ErrNotExist) {
			continue
		}
		yearMonth := filepath.Dir(relative)
		if yearMonth == "." {
			yearMonth = "unknown"
		}
		trash := filepath.Join(p.config.DeletedDir, "trash", yearMonth, asset.ID.String(), filepath.Base(relative))
		if _, statErr := os.Stat(trash); errors.Is(statErr, os.ErrNotExist) {
			continue
		}
		err = errors.Join(err, copyFileData(trash, src))
	}
	return err
}

func (p *Pipeline) removeDerivedFiles(asset *model.MediaAsset, dirs touchedDirs) {
	for _, derived := range []struct {
		dir  string
		path *string
	}{{p.config.ThumbsDir, asset.ThumbPath}, {p.config.PreviewDir, asset.PreviewPath}} {
		if derived.path != nil {
			dirs.removeDerived(derived.dir, *derived.path)
		}
	}
}

func (p *Pipeline) removeAIDerived(asset *model.MediaAsset, dirs touchedDirs) {
	if p.config.AIDir == "" {
		return
	}
	var candidates []string
	if asset.PreviewPath != nil {
		candidates = append(candidates, *asset.PreviewPath)
	}
	if asset.ThumbPath != nil {
		candidates = append(candidates, *asset.ThumbPath)
	}
	candidates = append(candidates, asset.FilePath)
	aiPath := galleryfs.AIDerivedPath(filepath.Dir(p.config.AIDir), candidates...)
	if rel, err := filepath.Rel(p.config.AIDir, aiPath); aiPath != "" && err == nil {
		dirs.removeDerived(p.config.AIDir, rel)
	}
}

// moveDuplicateToDeleted 将摄入阶段判重的源文件归档到 Deleted/duplicates（重名时追加序号后缀）。
func (p *Pipeline) moveDuplicateToDeleted(filePath string) error {
	duplicatesDir := filepath.Join(p.config.DeletedDir, "duplicates")
	if err := os.MkdirAll(duplicatesDir, 0755); err != nil {
		return fmt.Errorf("创建重复文件目录失败: %w", err)
	}

	originalFileName := filepath.Base(filePath)
	uniqueFileName := generateUniqueFileName(duplicatesDir, originalFileName)
	dst := filepath.Join(duplicatesDir, uniqueFileName)
	return moveFile(filePath, dst)
}

type touchedDirs map[string]map[string]struct{}

func (dirs touchedDirs) add(base, relFile string) {
	dir := filepath.Dir(relFile)
	if dir == "." {
		return
	}
	if dirs[base] == nil {
		dirs[base] = make(map[string]struct{})
	}
	dirs[base][dir] = struct{}{}
}

func (dirs touchedDirs) removeDerived(base, path string) {
	rel, ok := galleryfs.RelativePath(path)
	if !ok {
		return
	}
	if err := os.Remove(filepath.Join(base, rel)); err == nil {
		dirs.add(base, rel)
	} else if !errors.Is(err, os.ErrNotExist) {
		log.Printf("删除派生图失败: %v", err)
	}
}

func (dirs touchedDirs) prune() {
	for base, candidates := range dirs {
		root, err := os.OpenRoot(base)
		if err != nil {
			continue
		}
		for candidate := range candidates {
			for dir := candidate; dir != "."; dir = filepath.Dir(dir) {
				info, err := root.Lstat(dir)
				if errors.Is(err, os.ErrNotExist) {
					continue
				}
				if err != nil || !info.IsDir() || root.Remove(dir) != nil {
					break
				}
				log.Printf("清理空目录: %s", filepath.Join(base, dir))
			}
		}
		root.Close()
	}
}

// cleanEmptyDirsRecursive 递归清理空目录（自最深一层向上）
func (p *Pipeline) cleanEmptyDirsRecursive(rootDir string) {
	var dirs []string
	_ = filepath.WalkDir(rootDir, func(path string, d os.DirEntry, err error) error {
		if err == nil && d.IsDir() && path != rootDir {
			dirs = append(dirs, path)
		}
		return nil
	})

	// WalkDir 先访问父目录，倒序后先清理子目录。
	for i := len(dirs) - 1; i >= 0; i-- {
		dir := dirs[i]
		entries, err := os.ReadDir(dir)
		if err != nil || len(entries) > 0 {
			continue
		}
		if err := os.Remove(dir); err == nil {
			log.Printf("清理空目录: %s", dir)
		}
	}
}

func (p *Pipeline) ensureDirectories() error {
	dirs := []string{
		p.config.RawDir,
		p.config.MediaDir,
		p.config.ThumbsDir,
		p.config.PreviewDir,
		p.config.DeletedDir,
	}

	for _, dir := range dirs {
		if err := os.MkdirAll(dir, 0755); err != nil {
			return fmt.Errorf("创建目录 %s 失败: %w", dir, err)
		}
	}
	return nil
}

// generateUniqueFileName 在 dir 下生成不冲突的文件名（重名时追加 _1、_2…）
func generateUniqueFileName(dir, originalName string) string {
	ext := filepath.Ext(originalName)
	baseName := strings.TrimSuffix(originalName, ext)

	name := originalName
	for counter := 1; ; counter++ {
		if _, err := os.Stat(filepath.Join(dir, name)); errors.Is(err, os.ErrNotExist) {
			return name
		}
		name = fmt.Sprintf("%s_%d%s", baseName, counter, ext)
	}
}

// moveFile 优先同盘 rename，跨盘退化为落盘复制后删除。
func moveFile(src, dst string) error {
	if err := os.Rename(src, dst); err == nil {
		return nil
	}
	if err := copyFileData(src, dst); err != nil {
		_ = os.Remove(dst)
		return err
	}
	if srcInfo, err := os.Stat(src); err == nil {
		_ = os.Chmod(dst, srcInfo.Mode())
	}
	return os.Remove(src)
}

// strPtr 将非空字符串转为指针，空串返回 nil 以便数据库写入 NULL。
func strPtr(s string) *string {
	if s == "" {
		return nil
	}
	return &s
}

// copyFileData 流式复制并刷盘，出错时清理半成品。
func copyFileData(src, dst string) error {
	srcFile, err := os.Open(src)
	if err != nil {
		return fmt.Errorf("读取源文件失败: %w", err)
	}
	defer srcFile.Close()

	dstFile, err := os.Create(dst)
	if err != nil {
		return fmt.Errorf("写入目标文件失败: %w", err)
	}
	if _, err := io.Copy(dstFile, srcFile); err != nil {
		dstFile.Close()
		_ = os.Remove(dst)
		return fmt.Errorf("写入目标文件失败: %w", err)
	}
	if err := errors.Join(dstFile.Sync(), dstFile.Close()); err != nil {
		_ = os.Remove(dst)
		return fmt.Errorf("落盘目标文件失败: %w", err)
	}
	return nil
}
