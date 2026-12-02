package data_handler

// 时迹（trace）修订备份接口：由手机端负责合并，服务端仅做结构校验与乐观锁存取。

import (
	"encoding/json"
	"errors"
	"net/http"

	"github.com/gin-gonic/gin"

	"monarch/internal/repository/data_repo"
)

// GetTraceBackup 返回当前时迹备份快照与修订号（无备份时 revision=0, snapshot=null）。
func GetTraceBackup(c *gin.Context) {
	revision, snapshot, err := data_repo.GetTraceBackup(c.Request.Context())
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取时迹备份失败"})
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, gin.H{"revision": revision, "snapshot": snapshot})
}

// PutTraceBackup 校验 format_version=1 快照并按 base revision 乐观锁写入，冲突返回 409。
func PutTraceBackup(c *gin.Context) {
	var request struct {
		Revision *int64          `json:"revision"`
		Snapshot json.RawMessage `json:"snapshot"`
	}
	var snapshot struct {
		Version  int               `json:"format_version"`
		Scenes   []json.RawMessage `json:"scenes"`
		Items    []json.RawMessage `json:"items"`
		Tags     []json.RawMessage `json:"tags"`
		Sessions []json.RawMessage `json:"sessions"`
	}
	c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, 32<<20)
	if c.ShouldBindJSON(&request) != nil || request.Revision == nil || *request.Revision < 0 ||
		json.Unmarshal(request.Snapshot, &snapshot) != nil || snapshot.Version != 1 ||
		snapshot.Scenes == nil || snapshot.Items == nil || snapshot.Tags == nil || snapshot.Sessions == nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "时迹备份或修订号无效"})
		return
	}
	nextRevision, err := data_repo.PutTraceBackup(c.Request.Context(), *request.Revision, request.Snapshot)
	if errors.Is(err, data_repo.ErrTraceBackupConflict) {
		c.JSON(http.StatusConflict, gin.H{"error": err.Error()})
		return
	}
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "写入时迹备份失败"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"revision": nextRevision})
}
