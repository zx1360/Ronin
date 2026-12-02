package data_handler

// 校验客户端待上传图片中哪些已存在于服务端模块目录，并在 essay 模块回传支持的 schema 版本。

import (
	"net/http"
	"os"
	"path/filepath"

	"github.com/gin-gonic/gin"

	"monarch/internal/galleryfs"
	"monarch/internal/model"
)

// CheckImagesRequest 定义客户端待上传图片存在性检查及随笔 schema 协商请求。
type CheckImagesRequest struct {
	Filenames          []string `json:"filenames"`
	EssaySchemaVersion int      `json:"essay_schema_version"`
}

// CheckImagesResponse 返回服务端已存在和缺失的图片文件名；essay 模块额外回传协商后的 schema 版本。
type CheckImagesResponse struct {
	Existing           []string `json:"existing"`
	Missing            []string `json:"missing"`
	EssaySchemaVersion int      `json:"essay_schema_version,omitempty"`
}

// CheckImagesHandler 校验文件名安全后检查模块图片目录中的非空常规文件，供客户端跳过重复上传。
func CheckImagesHandler(c *gin.Context) {
	moduleName := c.Param("module")
	if !validModule(moduleName) {
		c.JSON(http.StatusNotFound, gin.H{"error": "模块未找到"})
		return
	}

	var req CheckImagesRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "请求格式无效: " + err.Error()})
		return
	}

	existing := make([]string, 0)
	missing := make([]string, 0)
	imageDir := moduleImageDir(moduleName)

	for _, filename := range req.Filenames {
		if !galleryfs.IsSafeFileName(filename) {
			c.JSON(http.StatusBadRequest, gin.H{"error": "无效的图片文件名"})
			return
		}
		fullPath := filepath.Join(imageDir, filename)

		if info, err := os.Stat(fullPath); err == nil && info.Mode().IsRegular() && info.Size() > 0 {
			existing = append(existing, filename)
		} else {
			missing = append(missing, filename)
		}
	}

	version := 0
	if moduleName == "essay" {
		version = model.EssaySchemaFor(req.EssaySchemaVersion)
	}
	c.JSON(http.StatusOK, CheckImagesResponse{
		Existing:           existing,
		Missing:            missing,
		EssaySchemaVersion: version,
	})
}
