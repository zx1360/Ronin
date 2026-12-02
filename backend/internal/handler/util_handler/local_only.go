package util_handler

// 提供本机回环与同源校验中间件，以及请求实际监听端口识别工具。

import (
	"net"
	"net/http"
	"net/url"
	"strings"

	"github.com/gin-gonic/gin"

	"monarch/internal/config"
)

// LocalOnly 限制接口仅本机（回环地址）可访问，供网页运维端的本机能力接口使用。
//
// 只认 TCP 对端地址：X-Forwarded-For / X-Real-IP 可被伪造，不能作为"本机"的依据
// （反代场景下网页端的本机能力接口本就不该暴露）。
func LocalOnly() gin.HandlerFunc {
	return func(c *gin.Context) {
		if !isLoopbackAddr(c.Request.RemoteAddr) {
			c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "该接口仅限本机访问"})
			return
		}
		host := c.Request.Host
		if name, _, err := net.SplitHostPort(host); err == nil {
			host = name
		}
		host = strings.Trim(host, "[]")
		origin, err := url.Parse(c.GetHeader("Origin"))
		scheme := "http"
		if c.Request.TLS != nil {
			scheme = "https"
		}
		if (!strings.EqualFold(host, "localhost") && !isLoopbackAddr(host)) ||
			(c.GetHeader("Origin") != "" && (err != nil || origin.Scheme != scheme || !strings.EqualFold(origin.Host, c.Request.Host))) {
			c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "仅允许本机同源页面访问"})
			return
		}
		c.Header("Cache-Control", "no-store")
		c.Next()
	}
}

// isLoopbackAddr 判断 "host:port" 形式的对端地址是否为本机回环地址。
func isLoopbackAddr(remoteAddr string) bool {
	host := remoteAddr
	if parsedHost, _, err := net.SplitHostPort(remoteAddr); err == nil {
		host = parsedHost
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

// ServedPort 返回本次请求实际落在的监听端口。
//
// 服务端同时监听 HTTPS 与 HTTP 两个端口，界面要如实回显"你现在是从哪个地址打开的"，
// 因此不能固定返回配置里的某一个端口。
func ServedPort(c *gin.Context) string {
	if addr, ok := c.Request.Context().Value(http.LocalAddrContextKey).(net.Addr); ok {
		if _, port, err := net.SplitHostPort(addr.String()); err == nil && port != "" {
			return port
		}
	}
	if _, port, err := net.SplitHostPort(c.Request.Host); err == nil && port != "" {
		return port
	}
	return config.NetConf.LocalPort
}
