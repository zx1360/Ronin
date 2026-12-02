// Package util_handler 提供通用安全中间件（API Key 鉴权、IP 封禁、本机同源校验）、健康检查、系统存储概览与异步任务公共路由。
package util_handler

import (
	"crypto/subtle"
	"fmt"
	"net"
	"net/http"
	"os"
	"time"

	"github.com/gin-gonic/gin"
)

// APIKeyAuth 校验 API 密钥，并按 TCP 对端地址记录非回环 IP 的失败封禁（回环地址不封禁）。
// 支持 X-API-Key 请求头；本机回环的 GET/HEAD 也允许使用 api_key 查询参数并附加 LocalOnly 同源校验。
func APIKeyAuth(banLogPath string) gin.HandlerFunc {
	limiter := newIPRateLimiter(banLogPath)
	localOnly := LocalOnly()
	return func(c *gin.Context) {
		peerIsLocal := isLoopbackAddr(c.Request.RemoteAddr)
		clientIP, _, err := net.SplitHostPort(c.Request.RemoteAddr)
		if err != nil {
			clientIP = c.Request.RemoteAddr
		}

		if !peerIsLocal {
			if expiry := limiter.banExpiry(clientIP); !expiry.IsZero() {
				respondBanned(c, expiry)
				return
			}
		}

		expectedKey := os.Getenv("API_KEY_SERVER")
		if expectedKey == "" {
			if peerIsLocal {
				localOnly(c)
				return
			}
			c.AbortWithStatusJSON(http.StatusServiceUnavailable, gin.H{"error": "服务端未配置 API 密钥"})
			return
		}

		apiKey := c.GetHeader("X-API-Key")
		useQuery := apiKey == "" && peerIsLocal && (c.Request.Method == http.MethodGet || c.Request.Method == http.MethodHead)
		if useQuery {
			apiKey = c.Query("api_key")
		}
		if subtle.ConstantTimeCompare([]byte(apiKey), []byte(expectedKey)) == 1 {
			if useQuery {
				localOnly(c)
				return
			}
			c.Next()
			return
		}

		if !peerIsLocal {
			if expiry := limiter.recordFailure(clientIP); !expiry.IsZero() {
				respondBanned(c, expiry)
				return
			}
		}

		if apiKey == "" {
			c.AbortWithStatusJSON(http.StatusUnauthorized, gin.H{"error": "缺少 API 密钥"})
			return
		}
		c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "无效的 API 密钥"})
	}
}

func respondBanned(c *gin.Context, expiry time.Time) {
	c.AbortWithStatusJSON(http.StatusForbidden, gin.H{
		"error":   "ip_banned",
		"message": fmt.Sprintf("由于频繁无效请求，此 IP 已被临时封禁，解封时间: %s", expiry.Format(timeLayout)),
	})
}
