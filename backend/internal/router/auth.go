package router

// 路由级选择性 API Key 鉴权封装，对健康检查与本机运维路径免检。

import (
	"strings"

	"github.com/gin-gonic/gin"

	"monarch/internal/handler/util_handler"
)

// selectiveAuth 为健康检查和由 LocalOnly 保护的运维路由保留例外。
func selectiveAuth(banLogPath string) gin.HandlerFunc {
	auth := util_handler.APIKeyAuth(banLogPath)
	return func(c *gin.Context) {
		path := c.Request.URL.Path
		if path == "/API/test" ||
			strings.HasPrefix(path, "/API/ops/local/") ||
			path == "/ops" ||
			strings.HasPrefix(path, "/ops/") {
			c.Next()
			return
		}
		auth(c)
	}
}
