package ai

// 本地 Ollama 服务生命周期管理、已安装模型元数据缓存与状态探测。

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"monarch/internal/config"
	"monarch/internal/service/taskengine"
)

// Ollama 封装本地 Ollama 服务：优先复用用户自启实例，按需拉起并在空闲后回收。
type Ollama struct {
	cfg    config.AiConfig
	getCfg func() config.AiConfig
	client *http.Client

	mu        sync.Mutex
	proc      *exec.Cmd // 仅自拉 ollama serve 时非空
	procDone  chan struct{}
	lastUsed  time.Time
	active    int
	keepAlive time.Duration
	closed    bool

	modelsMu sync.Mutex
	models   []ModelInfo
	modelsAt time.Time
}

// NewOllama 构造本地 Ollama 客户端；getCfg 非空时每次调用动态读取最新运行时配置。
func NewOllama(cfg config.AiConfig, getCfg func() config.AiConfig) *Ollama {
	return &Ollama{
		cfg:    cfg,
		getCfg: getCfg,
		client: &http.Client{Timeout: 10 * time.Minute},
	}
}

func (o *Ollama) currentConfig() config.AiConfig {
	if o.getCfg == nil {
		return o.cfg
	}
	return o.getCfg()
}

// Ready 报告依赖是否齐备（服务未运行时，只要找到 ollama 可执行文件即视为可按需拉起）。
func (o *Ollama) Ready(ctx context.Context, model string) (bool, string) {
	models, err := o.ListModelInfo(ctx)
	if err != nil {
		if o.resolveExe() != "" {
			return true, ""
		}
		return false, err.Error()
	}
	if err := o.checkModel(models, model); err != nil {
		return false, err.Error()
	}
	return true, ""
}

// ModelInfo 描述单个已安装 Ollama 模型的能力标记（生成、视觉、思考链）。
type ModelInfo struct {
	Name       string
	Completion bool
	Vision     bool
	Thinking   bool
	digest     string
}

var visionFamilies = map[string]bool{
	"clip": true, "mllama": true, "llava": true, "vision": true, "siglip": true,
	"qwen2vl": true, "qwen3vl": true, "gemma3": true, "minicpmv": true,
	"pixtral": true, "mistral3": true,
}

// ListModels 返回本机已安装的 Ollama 模型名称列表（复用 5 秒内存缓存）。
func (o *Ollama) ListModels(ctx context.Context) ([]string, error) {
	models, err := o.ListModelInfo(ctx)
	if err != nil {
		return nil, err
	}
	names := make([]string, 0, len(models))
	for _, m := range models {
		names = append(names, m.Name)
	}
	return names, nil
}

// ListModelInfo 返回已安装模型及其能力标记，缓存 5 秒并在 /api/tags 缺省 capabilities 时通过 /api/show 补全。
func (o *Ollama) ListModelInfo(ctx context.Context) ([]ModelInfo, error) {
	o.modelsMu.Lock()
	defer o.modelsMu.Unlock()
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if time.Since(o.modelsAt) >= 5*time.Second {
		models, err := o.loadModelInfo(ctx)
		if err != nil {
			return nil, err
		}
		o.models, o.modelsAt = models, time.Now()
	}
	return append([]ModelInfo(nil), o.models...), nil
}

func (o *Ollama) loadModelInfo(ctx context.Context) ([]ModelInfo, error) {
	reqCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()

	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, o.currentConfig().OllamaURL+"/api/tags", nil)
	if err != nil {
		return nil, err
	}
	resp, err := o.client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("Ollama 不可达: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("Ollama 返回 %d", resp.StatusCode)
	}

	var parsed struct {
		Models []struct {
			Name         string   `json:"name"`
			Digest       string   `json:"digest"`
			Capabilities []string `json:"capabilities"`
			Details      struct {
				Family   string   `json:"family"`
				Families []string `json:"families"`
			} `json:"details"`
		} `json:"models"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&parsed); err != nil {
		return nil, fmt.Errorf("解析 Ollama 模型列表失败: %w", err)
	}
	previous := make(map[string]ModelInfo, len(o.models))
	for _, info := range o.models {
		previous[info.Name] = info
	}
	models := make([]ModelInfo, 0, len(parsed.Models))
	for _, m := range parsed.Models {
		capabilities := m.Capabilities
		if len(capabilities) == 0 {
			if cached := previous[m.Name]; m.Digest != "" && cached.digest == m.Digest {
				models = append(models, cached)
				continue
			}
			capabilities = o.showCapabilities(reqCtx, m.Name)
		}
		info := ModelInfo{Name: m.Name, Completion: true}
		if len(capabilities) > 0 {
			info.digest = m.Digest
			info.Completion = hasCapability(capabilities, "completion")
			info.Vision = hasCapability(capabilities, "vision")
			info.Thinking = hasCapability(capabilities, "thinking")
		} else {
			// 兼容未上报 capabilities 的 Ollama 版本，按家族与模型名回退推断视觉和思考链支持。
			families := append([]string{m.Details.Family}, m.Details.Families...)
			for _, family := range families {
				if visionFamilies[strings.ToLower(strings.TrimSpace(family))] {
					info.Vision = true
					break
				}
			}
			info.Thinking = SupportsThinking(m.Name)
		}
		models = append(models, info)
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	return models, nil
}

func (o *Ollama) showCapabilities(ctx context.Context, name string) []string {
	body, _ := json.Marshal(map[string]string{"model": name})
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, o.currentConfig().OllamaURL+"/api/show", bytes.NewReader(body))
	if err != nil {
		return nil
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := o.client.Do(req)
	if err != nil {
		return nil
	}
	defer resp.Body.Close()
	var parsed struct {
		Capabilities []string                   `json:"capabilities"`
		ModelInfo    map[string]json.RawMessage `json:"model_info"`
	}
	if resp.StatusCode != http.StatusOK || json.NewDecoder(resp.Body).Decode(&parsed) != nil {
		return nil
	}
	if len(parsed.Capabilities) == 0 {
		for key := range parsed.ModelInfo {
			if strings.HasSuffix(key, ".pooling_type") {
				return []string{"embedding"}
			}
		}
	}
	return parsed.Capabilities
}

func hasCapability(capabilities []string, want string) bool {
	for _, item := range capabilities {
		if strings.EqualFold(strings.TrimSpace(item), want) {
			return true
		}
	}
	return false
}

func (o *Ollama) resolveExe() string {
	if exe := strings.TrimSpace(o.cfg.OllamaExe); exe != "" {
		return exe
	}
	if path, err := exec.LookPath("ollama"); err == nil {
		return path
	}
	return ""
}

// EnsureReady 确保 Ollama 可用：已运行则复用，否则按需拉起，空闲由 Engine.reapLoop 回收。
func (o *Ollama) EnsureReady(ctx context.Context, model string) error {
	o.beginRequest()
	defer o.endRequest()
	if err := ctx.Err(); err != nil {
		return err
	}
	o.mu.Lock()
	closed := o.closed
	o.mu.Unlock()
	if closed {
		return errors.New("Ollama 客户端已关闭")
	}
	o.RefreshModels()
	if models, err := o.ListModelInfo(ctx); err == nil {
		return o.checkModel(models, model)
	}

	exe := o.resolveExe()
	if exe == "" {
		return fmt.Errorf("Ollama 不可达且未找到 ollama 可执行文件（可配置 OLLAMA_EXE）")
	}

	o.mu.Lock()
	if o.closed || ctx.Err() != nil {
		o.mu.Unlock()
		return errors.New("Ollama 启动已取消")
	}
	if o.proc == nil {
		cmd := exec.Command(exe, "serve")
		cmd.Env = os.Environ()
		if err := cmd.Start(); err != nil {
			o.mu.Unlock()
			return fmt.Errorf("启动 ollama serve 失败: %w", err)
		}
		if err := yieldToInteractive(cmd.Process.Pid); err != nil {
			log.Printf("[AI:ollama] 降低进程优先级失败（不影响推理）: %v", err)
		}
		done := make(chan struct{})
		o.proc = cmd
		o.procDone = done
		o.lastUsed = time.Now()
		go func(c *exec.Cmd, ch chan struct{}) {
			_ = c.Wait()
			close(ch)
			o.mu.Lock()
			if o.proc == c {
				o.proc = nil
				o.procDone = nil
				o.keepAlive = 0
			}
			o.mu.Unlock()
		}(cmd, done)
		log.Printf("[AI:ollama] 已按需启动 ollama serve (pid=%d, OLLAMA_MODELS=%q)",
			cmd.Process.Pid, os.Getenv("OLLAMA_MODELS"))
	}
	o.mu.Unlock()

	deadline := time.Now().Add(30 * time.Second)
	var lastErr error
	for time.Now().Before(deadline) {
		models, err := o.ListModelInfo(ctx)
		if err == nil {
			return o.checkModel(models, model)
		}
		lastErr = err
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(time.Second):
		}
	}
	return fmt.Errorf("ollama serve 启动后仍未就绪: %v", lastErr)
}

// matchModelName 匹配已安装的 Ollama 模型名（忽略大小写，兼容省略 `:latest` 标签的写法）。
func matchModelName(installed, requested string, allowLatest bool) bool {
	return strings.EqualFold(installed, requested) || (allowLatest && strings.EqualFold(installed, requested+":latest"))
}

func (o *Ollama) checkModel(models []ModelInfo, model string) error {
	if model == "" {
		return nil
	}
	for _, info := range models {
		if matchModelName(info.Name, model, true) {
			if !info.Completion {
				return fmt.Errorf("模型 %s 不支持对话生成", info.Name)
			}
			return nil
		}
	}
	return fmt.Errorf("模型 %s 未安装，请检查 Ollama 模型库（后端自启时使用 %q）", model, o.modelRoot())
}

// RefreshModels 清空已安装模型列表缓存，使下次查询立即请求 Ollama。
func (o *Ollama) RefreshModels() {
	o.modelsMu.Lock()
	o.modelsAt = time.Time{}
	o.modelsMu.Unlock()
}

func (o *Ollama) modelRoot() string {
	if root := strings.TrimSpace(os.Getenv("OLLAMA_MODELS")); root != "" {
		return root
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "(默认目录)"
	}
	return filepath.Join(home, ".ollama", "models")
}

// SupportsThinking 在 Ollama 未上报 capabilities 时按模型名粗略判断思考链支持。
func SupportsThinking(model string) bool {
	name := strings.ToLower(model)
	if i := strings.LastIndex(name, "/"); i >= 0 {
		name = name[i+1:]
	}
	return strings.HasPrefix(name, "qwen3") ||
		strings.HasPrefix(name, "deepseek-r1") ||
		strings.Contains(name, "thinking")
}

func (o *Ollama) beginRequest() {
	o.mu.Lock()
	o.active++
	o.mu.Unlock()
}

func (o *Ollama) endRequest() {
	o.mu.Lock()
	o.active--
	o.lastUsed = time.Now()
	o.mu.Unlock()
}

func (o *Ollama) reapIdle(idle time.Duration) {
	o.mu.Lock()
	idleFor := time.Since(o.lastUsed)
	if o.proc == nil || o.active != 0 || idleFor < max(idle, o.keepAlive) {
		o.mu.Unlock()
		return
	}
	proc, done := o.detachProcLocked()
	o.mu.Unlock()

	log.Printf("[AI:ollama] 空闲 %s，回收按需拉起的 ollama serve", idleFor.Truncate(time.Second))
	stopOllamaProc(proc, done)
}

// StopServer 停止由 Monarch 按需拉起的 ollama serve 进程（不影响外部自启实例）。
func (o *Ollama) StopServer() {
	o.mu.Lock()
	proc, done := o.detachProcLocked()
	o.mu.Unlock()
	stopOllamaProc(proc, done)
}

func (o *Ollama) detachProcLocked() (*exec.Cmd, chan struct{}) {
	proc, done := o.proc, o.procDone
	o.proc, o.procDone = nil, nil
	o.keepAlive = 0
	return proc, done
}

func stopOllamaProc(proc *exec.Cmd, done chan struct{}) {
	if proc == nil {
		return
	}
	taskengine.KillProcessTree(proc)
	if done != nil {
		<-done
	}
}

// Shutdown 标记客户端关闭、停止自拉 ollama serve 并关闭空闲 HTTP 连接。
func (o *Ollama) Shutdown() {
	o.mu.Lock()
	o.closed = true
	proc, done := o.detachProcLocked()
	o.mu.Unlock()
	stopOllamaProc(proc, done)
	o.client.CloseIdleConnections()
}

// OllamaState 为状态页与健康检查返回的 Ollama 完整状态快照。
type OllamaState struct {
	OllamaProcessState
	URL                     string   `json:"url"`
	Model                   string   `json:"model"`
	NumCtx                  int      `json:"num_ctx"`
	Reachable               bool     `json:"reachable"`
	ModelReady              bool     `json:"model_ready"`
	Error                   string   `json:"error,omitempty"`
	Models                  []string `json:"models,omitempty"`
	ModelRoot               string   `json:"model_root"`
	KeepAlive               string   `json:"keep_alive"`
	KeepAliveDefaultSeconds int      `json:"keep_alive_default_seconds"`
	Thinking                bool     `json:"thinking"`
}

// OllamaProcessState 描述自拉 Ollama 子进程与当前活跃模型的轻量状态（不发起网络探测）。
type OllamaProcessState struct {
	ActiveModel string `json:"active_model"`
	LastSwitch  string `json:"last_switch,omitempty"`
	OwnedServer bool   `json:"owned_server"`
	PID         int    `json:"pid"`
	IdleSeconds int    `json:"idle_seconds"`
}

// ProcessState 返回自拉 Ollama 子进程的运行与空闲状态快照。
func (o *Ollama) ProcessState() OllamaProcessState {
	o.mu.Lock()
	defer o.mu.Unlock()
	state := OllamaProcessState{}
	if o.proc != nil && o.proc.Process != nil {
		state.OwnedServer = true
		state.PID = o.proc.Process.Pid
		if !o.lastUsed.IsZero() {
			state.IdleSeconds = int(time.Since(o.lastUsed).Seconds())
		}
	}
	return state
}

func (o *Ollama) snapshot(model string) OllamaState {
	cfg := o.currentConfig()
	return OllamaState{
		OllamaProcessState:      o.ProcessState(),
		URL:                     cfg.OllamaURL,
		Model:                   model,
		NumCtx:                  cfg.OllamaVLMCTX,
		KeepAlive:               fmt.Sprintf("对话请求下发 %ds；批量标注沿用 Ollama 默认（无请求 5 分钟后卸载模型）", int(cfg.OllamaKeepAlive.Seconds())),
		KeepAliveDefaultSeconds: int(cfg.OllamaKeepAlive.Seconds()),
		Thinking:                SupportsThinking(model),
		ModelRoot:               o.modelRoot(),
	}
}

// State 探测 Ollama 可达性与目标模型就绪状态，返回完整状态快照。
func (o *Ollama) State(ctx context.Context, model string) OllamaState {
	state := o.snapshot(model)
	models, err := o.ListModelInfo(ctx)
	if err != nil {
		state.Error = err.Error()
		if o.resolveExe() != "" {
			state.Error = fmt.Sprintf("%s；可按需拉起（点「启动模型」，模型目录 %s）", state.Error, state.ModelRoot)
		}
		return state
	}
	state.Reachable = true
	names := make([]string, 0, len(models))
	for _, info := range models {
		names = append(names, info.Name)
	}
	state.Models = names
	if model != "" {
		if err := o.checkModel(models, model); err != nil {
			state.Error = err.Error()
		} else {
			state.ModelReady = true
		}
	}
	for _, info := range models {
		if matchModelName(info.Name, model, true) {
			state.Thinking = info.Thinking
			break
		}
	}
	return state
}
