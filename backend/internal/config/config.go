// Package config 加载环境变量与 .env 配置，并管理 AI 运行时参数、运维网页偏好与回顾预设的持久化 JSON 存储。
package config

import (
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/joho/godotenv"

	"monarch/internal/textutil"
)

// AppConfig 定义静态资源、数据文件与画廊媒体目录路径。
type AppConfig struct {
	StaticDir  string
	DataDir    string
	GalleryDir string
}

// NetConfig 定义服务端监听端口；HTTPS 对局域网开放，HTTP 仅监听回环。
type NetConfig struct {
	LocalPort     string // HTTPS
	LocalHTTPPort string // HTTP
}

// DbConfig 定义 SQLite 数据库文件与幂等建表脚本路径。
type DbConfig struct {
	File       string // 数据库文件（相对路径按 backend/ 解析）
	SchemaFile string // 幂等建表脚本（references/db/sqlite.sql）
}

// ComixConfig 定义 comix 爬虫集成配置（子进程调用 python -m comix.cli）。
type ComixConfig struct {
	Python      string // python 可执行文件（默认 "python"）
	Root        string // comix 项目根目录（含 comix 包与 util 包）
	StorageRoot string // 漫画图片存储根目录（COMIC_STORAGE_ROOT）
}

// GalleryConfig 定义 Gallery CLI 可执行文件路径配置。
type GalleryConfig struct {
	Exe string // gallery CLI 可执行文件（相对路径按 backend/ 解析）
}

// OpsConfig 定义 Northstar 运维网页端构建产物目录配置。
type OpsConfig struct {
	WebDir string // 网页端构建产物目录（ops/web/dist/）
}

// AiConfig 定义 AI 侧车、Ollama 与后台队列基础配置；其中可调运行时项可被 ai_config.json 覆盖。
type AiConfig struct {
	Enabled         bool          // 总开关；false 时不启动 worker（API 仍可查看状态）
	Python          string        // 侧车解释器；留空则自动探测 tools/ai/.venv
	SidecarDir      string        // 侧车项目目录（含 ronin_ai 包）
	IdleTimeout     time.Duration // 侧车空闲多久后退出
	BatchSize       int           // 单批媒体数（一次进程调用摊薄模型加载成本）
	JobTimeout      time.Duration // 单批处理超时
	MaxAttempts     int           // 单条任务最大尝试次数
	EmbedModel      string        // SigLIP 模型标识
	OllamaURL       string
	OllamaVLMCTX    int           // VLM 请求的上下文长度（token）
	OllamaKeepAlive time.Duration // 对话请求显式下发的模型驻留时长（前端"后端默认值"即此项）
	OllamaIdle      time.Duration // 自拉的 ollama serve 空闲多久后回收（应大于模型 keep_alive）
	OllamaExe       string        // 留空则从 PATH 探测；用于按需拉起 ollama serve
	Device          string        // 侧车推理设备：auto=Windows 上启用 DirectML，cpu=全部回退 CPU
	AutoCaps        []string      // 入库后自动入队的能力（ai_config.json 可覆盖）
}

// 全局配置快照，由 Load 在启动阶段填充，部分 AI 项随后由 ConfigStore.ApplyTo 覆盖。
var (
	AppConf     AppConfig
	NetConf     NetConfig
	DbConf      DbConfig
	ComixConf   ComixConfig
	GalleryConf GalleryConfig
	OpsConf     OpsConfig
	AiConf      AiConfig
)

// Load 从 .env 与环境变量加载配置，并校验必要项。
func Load() error {
	_ = godotenv.Load()

	AppConf.StaticDir = os.Getenv("STATIC_DIR")
	AppConf.DataDir = envAbsOr("DATA_DIR", "data")
	AppConf.GalleryDir = os.Getenv("GALLERY_DIR")

	NetConf.LocalPort = os.Getenv("LOCAL_PORT")
	NetConf.LocalHTTPPort = os.Getenv("LOCAL_HTTP_PORT")

	DbConf.File = envString("DB_FILE", filepath.Join("data", "monarch.db"))
	DbConf.SchemaFile = envString("DB_SCHEMA_FILE", filepath.Join("references", "db", "sqlite.sql"))

	ComixConf.Python = envString("COMIX_PYTHON", "python")
	ComixConf.Root = os.Getenv("COMIX_ROOT")
	ComixConf.StorageRoot = envAbsOr("COMIC_STORAGE_ROOT", "")

	GalleryConf.Exe = envAbsOr("GALLERY_CLI", filepath.Join("gizmos", "gallery.exe"))

	OpsConf.WebDir = envAbsOr("OPS_WEB_DIR", filepath.Join("..", "ops", "web", "dist"))

	loadAiConfig()

	return Validate()
}

func envAbsOr(key, def string) string {
	value := envString(key, def)
	if value == "" {
		return ""
	}
	if abs, err := filepath.Abs(value); err == nil {
		return abs
	}
	return value
}

func loadAiConfig() {
	AiConf.Enabled = os.Getenv("AI_ENABLED") != "false"
	AiConf.Python = strings.TrimSpace(os.Getenv("AI_PYTHON"))
	AiConf.SidecarDir = envAbsOr("AI_SIDECAR_DIR", filepath.Join("tools", "ai"))
	AiConf.IdleTimeout = envSeconds("AI_IDLE_TIMEOUT", 120)
	AiConf.JobTimeout = envSeconds("AI_JOB_TIMEOUT", 900)
	AiConf.BatchSize = envInt("AI_BATCH_SIZE", 32, 1, 512)
	AiConf.MaxAttempts = envInt("AI_MAX_ATTEMPTS", 3, 1, 20)
	AiConf.EmbedModel = envString("AI_EMBED_MODEL", "siglip2-base-patch16-224")
	AiConf.OllamaURL = strings.TrimRight(envString("OLLAMA_URL", "http://127.0.0.1:11434"), "/")
	AiConf.OllamaVLMCTX = envInt("OLLAMA_VLM_CTX", 65536, 2048, 262144)
	AiConf.OllamaKeepAlive = envSeconds("OLLAMA_KEEP_ALIVE", 300)
	// 自拉服务的回收应晚于模型卸载。
	AiConf.OllamaIdle = envSeconds("OLLAMA_IDLE_TIMEOUT", 360)
	AiConf.OllamaExe = strings.TrimSpace(os.Getenv("OLLAMA_EXE"))
	AiConf.Device = parseDevice(envString("AI_DEVICE", "auto"))
	AiConf.AutoCaps = parseAutoCaps(envString("AI_AUTO_CAPS", "phash,embed,face,ocr"))
}

func parseDevice(raw string) string {
	if strings.EqualFold(strings.TrimSpace(raw), "cpu") {
		return "cpu"
	}
	return "auto"
}

func parseAutoCaps(raw string) []string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "none", "off":
		return nil
	default:
		return textutil.SplitCSV(raw)
	}
}

func envString(key, def string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return def
}

func envInt(key string, def, min, max int) int {
	v, err := strconv.Atoi(strings.TrimSpace(os.Getenv(key)))
	if err != nil || v < min || v > max {
		return def
	}
	return v
}

func envSeconds(key string, def int) time.Duration {
	return time.Duration(envInt(key, def, 1, 86400)) * time.Second
}

// Validate 校验服务启动必需的环境变量是否均已非空配置。
func Validate() error {
	required := map[string]string{
		"STATIC_DIR":      AppConf.StaticDir,
		"GALLERY_DIR":     AppConf.GalleryDir,
		"LOCAL_PORT":      NetConf.LocalPort,
		"LOCAL_HTTP_PORT": NetConf.LocalHTTPPort,
		"DB_FILE":         DbConf.File,
	}

	var missing []string
	for key, val := range required {
		if strings.TrimSpace(val) == "" {
			missing = append(missing, key)
		}
	}

	if len(missing) > 0 {
		return fmt.Errorf("缺少必要的环境变量: %s", strings.Join(missing, ", "))
	}

	return nil
}
