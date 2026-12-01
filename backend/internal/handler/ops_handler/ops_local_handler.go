package ops_handler

import (
	"errors"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/gin-gonic/gin"

	"monarch/internal/config"
	"monarch/internal/galleryfs"
	"monarch/internal/handler/util_handler"
	"monarch/internal/service/ai"
	"monarch/internal/service/comix"
	"monarch/internal/service/gallery"
)

var store *config.OpsStore

func SetStore(s *config.OpsStore) { store = s }

func Bootstrap(c *gin.Context) {
	galleryOK, galleryMsg := gallery.Available()
	comixOK, comixMsg := comix.Available()

	c.JSON(http.StatusOK, gin.H{
		"apiKey":       os.Getenv("API_KEY_SERVER"),
		"settings":     store.Snapshot(),
		"settingsPath": absPath(store.Path()),
		"service": gin.H{
			"port": util_handler.ServedPort(c),
		},
		"paths": gin.H{
			"staticDir":    absPath(config.AppConf.StaticDir),
			"galleryDir":   absPath(config.AppConf.GalleryDir),
			"galleryMedia": absPath(filepath.Join(config.AppConf.GalleryDir, galleryfs.Media)),
			"opsWebDir":    absPath(config.OpsConf.WebDir),
			"dbFile":       absPath(config.DbConf.File),
		},
		"cli": gin.H{
			"gallery": gin.H{
				"path": gallery.ExecutablePath(), "available": galleryOK, "message": galleryMsg,
				"defaults": gallery.DefaultOptions(),
			},
			"comix": gin.H{
				"available": comixOK, "message": comixMsg, "root": config.ComixConf.Root,
			},
		},
		"deps": gin.H{
			"ffmpeg":  commandAvailable("ffmpeg"),
			"ffprobe": commandAvailable("ffprobe"),
		},
	})
}

// UpdateSettings 局部更新网页端界面偏好（未提供的项保持不变）。
func UpdateSettings(c *gin.Context) {
	var update config.OpsSettings
	if err := c.ShouldBindJSON(&update); err != nil {
		badRequest(c, "请求体无效: "+err.Error())
		return
	}
	if err := store.Update(update); err != nil {
		badRequest(c, err.Error())
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true, "data": gin.H{"settings": store.Snapshot()}})
}

func StartTask(c *gin.Context) {
	opt := gallery.DefaultOptions()
	if err := c.ShouldBindJSON(&opt); err != nil {
		badRequest(c, "请求体无效: "+err.Error())
		return
	}

	var afterExit func()
	if opt.Mode == gallery.ModeIngest && ai.Default != nil {
		afterExit = ai.Default.NotifyMediaImported
	}
	task, err := gallery.Start(opt, afterExit)
	if err != nil {
		badRequest(c, err.Error())
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true, "data": task.Summary()})
}

// Reveal 在资源管理器中定位文件或目录（网页端无法调用本机程序）。
//
// 接受绝对路径（path）或 gallery 库内相对路径（rel_path，与 gallery 根目录拼接）。
func Reveal(c *gin.Context) {
	var req struct {
		Path    string `json:"path"`
		RelPath string `json:"rel_path"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		badRequest(c, "请求体无效: "+err.Error())
		return
	}

	target, err := resolveRevealPath(req.Path, req.RelPath)
	if err != nil {
		badRequest(c, err.Error())
		return
	}
	if _, statErr := os.Stat(target); statErr != nil {
		badRequest(c, "路径不可用: "+target)
		return
	}

	// explorer 立即返回且退出码常非 0，仅关心启动失败并异步回收句柄。
	cmd := exec.Command("explorer.exe", "/select,"+target)
	if err := cmd.Start(); err != nil {
		badRequest(c, "打开资源管理器失败: "+err.Error())
		return
	}
	go func() { _ = cmd.Wait() }()
	c.JSON(http.StatusOK, gin.H{"ok": true, "data": gin.H{"path": target}})
}

// resolveRevealPath 归一化定位目标；相对路径只在 gallery 根目录内解析。
func resolveRevealPath(path, relPath string) (string, error) {
	if trimmed := strings.TrimSpace(path); trimmed != "" {
		if !filepath.IsAbs(trimmed) {
			return "", fmt.Errorf("path 必须是绝对路径: %s", trimmed)
		}
		return filepath.Clean(trimmed), nil
	}

	relative := strings.TrimSpace(relPath)
	if relative == "" {
		return "", errors.New("需要提供 path 或 rel_path")
	}
	root := absPath(config.AppConf.GalleryDir)
	target := filepath.Clean(filepath.Join(root, filepath.FromSlash(relative)))
	if !strings.HasPrefix(target, root+string(filepath.Separator)) {
		return "", fmt.Errorf("rel_path 越出 gallery 根目录: %s", relative)
	}
	return target, nil
}

func badRequest(c *gin.Context, msg string) {
	c.JSON(http.StatusBadRequest, gin.H{"ok": false, "error": msg})
}

// absPath 返回绝对路径（失败时原样返回，便于界面如实展示配置值）。
func absPath(path string) string {
	if strings.TrimSpace(path) == "" {
		return ""
	}
	if abs, err := filepath.Abs(path); err == nil {
		return abs
	}
	return path
}

// commandAvailable 报告外部命令是否可从 PATH 解析。
func commandAvailable(name string) bool {
	_, err := exec.LookPath(name)
	return err == nil
}
