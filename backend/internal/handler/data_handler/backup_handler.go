package data_handler

// 处理用户数据增量合并与在线编辑写入，串行协调附件暂存、引用校验与失败回滚。

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"os"
	"path/filepath"
	"sync"

	"monarch/internal/galleryfs"
	"monarch/internal/repository/data_repo"

	"github.com/gin-gonic/gin"
)

// backupMu 串行化附件目录替换、数据库合并与偏好文件读写，避免并发写入互相覆盖。
var backupMu sync.Mutex

// BackupHandler 处理客户端增量合并备份（接受 application/json 或含 files 附件的 multipart 表单；preferences 仅接受 multipart）。
func BackupHandler(c *gin.Context) {
	backup(c, false)
}

// EditHandler 处理在线编辑写入，强制要求 base_cursor 做乐观并发校验（仅支持 booklet / essay）。
func EditHandler(c *gin.Context) {
	backup(c, true)
}

func backup(c *gin.Context, guarded bool) {
	module := c.Param("module")
	if !validModule(module) {
		c.JSON(http.StatusNotFound, gin.H{"error": "模块未找到"})
		return
	}
	preferences := module == "preferences"
	imageDir := moduleImageDir(module)
	var rawBody []byte
	if c.ContentType() == "application/json" {
		if preferences {
			c.JSON(http.StatusBadRequest, gin.H{"error": "需要用户数据对象"})
			return
		}
		var err error
		rawBody, err = io.ReadAll(c.Request.Body)
		if err != nil {
			c.JSON(http.StatusBadRequest, gin.H{"error": "读取请求体失败: " + err.Error()})
			return
		}
	} else {
		if err := c.Request.ParseMultipartForm(10 << 20); err != nil {
			c.JSON(http.StatusBadRequest, gin.H{"error": "解析表单失败: " + err.Error()})
			return
		}
		defer c.Request.MultipartForm.RemoveAll()
		rawBody = []byte(c.PostForm("jsonData"))
	}
	trimmed := bytes.TrimSpace(rawBody)
	if len(trimmed) == 0 || trimmed[0] != '{' {
		c.JSON(http.StatusBadRequest, gin.H{"error": "需要用户数据对象"})
		return
	}
	var receipt *[]data_repo.EssayReceipt
	if module == "essay" && c.Query("receipt") == "1" {
		receipt = new([]data_repo.EssayReceipt)
	}
	writeData, refs, prefsBytes, err := prepareBackup(module, trimmed, guarded, receipt)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	backupMu.Lock()
	defer backupMu.Unlock()
	files := backupFiles{parent: filepath.Dir(imageDir)}
	defer files.close()
	var uploads []*multipart.FileHeader
	if c.Request.MultipartForm != nil {
		uploads = c.Request.MultipartForm.File["files"]
	}
	for _, file := range uploads {
		if !galleryfs.IsSafeFileName(file.Filename) || file.Size == 0 {
			c.JSON(http.StatusBadRequest, gin.H{"error": "无效的图片文件: " + file.Filename})
			return
		}
		if !refs[file.Filename] {
			c.JSON(http.StatusBadRequest, gin.H{"error": "上传图片未被数据引用: " + file.Filename})
			return
		}
		path := filepath.Join(imageDir, file.Filename)
		if old, err := os.ReadFile(path); err == nil && len(old) > 0 {
			incoming, err := file.Open()
			if err != nil {
				c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
				return
			}
			raw, err := io.ReadAll(incoming)
			incoming.Close()
			if err != nil || !bytes.Equal(old, raw) {
				c.JSON(http.StatusConflict, gin.H{"error": "图片同名且内容不同，请重新选择图片: " + file.Filename})
				return
			}
			continue
		} else if err != nil && !errors.Is(err, os.ErrNotExist) {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "读取已有图片失败: " + err.Error()})
			return
		}
		if err := files.add(path, func(path string) error {
			return c.SaveUploadedFile(file, path)
		}); err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "暂存图片失败: " + err.Error()})
			return
		}
	}
	for name := range refs {
		path := filepath.Join(imageDir, name)
		if !files.contains(path) {
			if info, err := os.Stat(path); err != nil || !info.Mode().IsRegular() || info.Size() == 0 {
				c.JSON(http.StatusBadRequest, gin.H{"error": "缺少引用图片: " + name})
				return
			}
		}
	}
	if preferences {
		if err := files.add(preferencesPath(), func(staged string) error {
			return os.WriteFile(staged, prefsBytes, 0o644)
		}); err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
			return
		}
		if err := files.removeUnusedImages(imageDir, refs); err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "准备清理偏好图片失败: " + err.Error()})
			return
		}
	}
	// 先安装附件，再提交数据库，确保提交后的引用可用。数据库写入或提交失败时，backupFiles.commit 还原文件。
	if err := files.commit(writeData); err != nil {
		response := gin.H{"error": "数据未写入: " + err.Error()}
		status := http.StatusInternalServerError
		switch {
		case errors.Is(err, data_repo.ErrSyncConflict):
			status = http.StatusConflict
			response["code"] = "sync_conflict"
		case errors.Is(err, data_repo.ErrInvalidData):
			status = http.StatusConflict
		}
		c.JSON(status, response)
		return
	}
	response := gin.H{"status": "success", "sync_version": data_repo.SyncVersion, "message": "数据合并完成"}
	if receipt != nil {
		response["essay_receipts"] = *receipt
	}
	c.JSON(http.StatusOK, response)
}

func prepareBackup(module string, raw []byte, guarded bool, receipt *[]data_repo.EssayReceipt) (func() error, map[string]bool, []byte, error) {
	switch module {
	case "booklet", "essay":
		var data data_repo.SyncData
		if err := json.Unmarshal(raw, &data); err != nil {
			return nil, nil, nil, err
		}
		if guarded && data.BaseCursor == nil {
			return nil, nil, nil, fmt.Errorf("在线编辑必须提供读取快照的 base_cursor")
		}
		if data.SyncVersion != data_repo.SyncVersion {
			return nil, nil, nil, fmt.Errorf("请更新客户端后使用增量合并同步（sync_version=2）")
		}
		refs, err := data.Images(module)
		if err != nil {
			return nil, nil, nil, err
		}
		return func() error { return data_repo.MergeSyncWithReceipt(module, data, receipt) }, refs, nil, nil
	case "preferences":
		if guarded {
			return nil, nil, nil, fmt.Errorf("在线编辑必须提供读取快照的 base_cursor")
		}
		var payload map[string]json.RawMessage
		if err := json.Unmarshal(raw, &payload); err != nil || payload == nil {
			return nil, nil, nil, fmt.Errorf("jsonData 必须为数据对象")
		}
		prefs, err := readPreferences(payload["preferences"])
		if err != nil {
			return nil, nil, nil, err
		}
		refs, err := preferenceImages(prefs)
		if err != nil {
			return nil, nil, nil, err
		}
		encoded, err := json.Marshal(prefs)
		if err != nil {
			return nil, nil, nil, err
		}
		return nil, refs, encoded, nil
	default:
		return nil, nil, nil, fmt.Errorf("不支持的模块: %s", module)
	}
}
