package util_handler

import (
	"net/http"

	"github.com/gin-gonic/gin"

	"monarch/internal/service/taskengine"
)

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
