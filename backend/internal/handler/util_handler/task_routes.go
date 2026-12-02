package util_handler

// 为 taskengine.Manager 注册统一的异步任务列表、详情查询与停止路由。

import (
	"net/http"

	"github.com/gin-gonic/gin"

	"monarch/internal/service/taskengine"
)

// RegisterTaskRoutes 在 group 下挂载 GET /tasks、GET /tasks/:task-id 与 POST /tasks/:task-id/stop，
// 响应统一使用 {"ok", "data"/"error"} 包络。
func RegisterTaskRoutes(group *gin.RouterGroup, manager *taskengine.Manager) {
	group.GET("/tasks", func(c *gin.Context) {
		c.JSON(http.StatusOK, gin.H{"ok": true, "data": gin.H{"tasks": manager.List()}})
	})
	group.GET("/tasks/:task-id", func(c *gin.Context) {
		task, err := manager.Get(c.Param("task-id"))
		if err != nil {
			c.JSON(http.StatusNotFound, gin.H{"ok": false, "error": err.Error()})
			return
		}
		c.JSON(http.StatusOK, gin.H{"ok": true, "data": task})
	})
	group.POST("/tasks/:task-id/stop", func(c *gin.Context) {
		id := c.Param("task-id")
		if err := manager.Stop(id); err != nil {
			c.JSON(http.StatusBadRequest, gin.H{"ok": false, "error": err.Error()})
			return
		}
		c.JSON(http.StatusOK, gin.H{"ok": true, "data": gin.H{"task_id": id, "status": taskengine.StatusKilled}})
	})
}
