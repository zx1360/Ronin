package gallery_handler

// 提供画廊图库唯一标识（library_id）查询与请求级图库归属校验中间件。

import (
	"net/http"

	"github.com/gin-gonic/gin"

	"monarch/internal/repository/gallery_repo"
)

// FetchLibrary 返回当前服务端画廊实例的唯一 library_id，供客户端绑定离线工作副本。
func FetchLibrary(c *gin.Context) {
	id, err := gallery_repo.LibraryID(c.Request.Context())
	if err != nil {
		respondRepoError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"library_id": id})
}

// CheckLibrary 校验查询参数 library_id 是否与当前服务端图库一致，不匹配时以 409 中止请求（未传参数时放行）。
func CheckLibrary(c *gin.Context) {
	expected := c.Query("library_id")
	if expected == "" {
		return
	}
	id, err := gallery_repo.LibraryID(c.Request.Context())
	if err != nil {
		respondRepoError(c, err)
		c.Abort()
		return
	}
	if id != expected {
		c.AbortWithStatusJSON(http.StatusConflict, gin.H{"error": "当前服务器不是本机缓存所属的图库"})
	}
}
