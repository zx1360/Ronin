package ai

// Python AI 侧车进程生命周期管理、NDJSON 批处理通信协议与依赖探测缓存。

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"golang.org/x/sync/semaphore"

	"monarch/internal/config"
	"monarch/internal/service/taskengine"
)

// 侧车 NDJSON 协议版本。
const sidecarProtocolVersion = 1

// 侧车 stdin 和 stdout 均使用 NDJSON。stdin 每批先写 v、capability、count 和可选的 params，
// 再写 count 条含 id 和 path 或 text 的输入。stdin 保持打开以复用进程，靠 count 划分批次。
// count=0 的 ping 返回 ready: true。普通响应逐条返回 id、ok 和 result 或 error。
// embed 和 embed_text 返回 dim、base64 编码的 int8 向量 vec 和量化 scale。
// face 的 embedding 是 512 个小端 float32 的 base64 编码，ocr 返回 text 和 lines。
type sidecarHeader struct {
	V          int            `json:"v"`
	Capability string         `json:"capability"`
	Count      int            `json:"count"`
	Params     map[string]any `json:"params,omitempty"`
}

// SidecarItem 请求条目：待处理的媒体（或待编码的文本）。
type SidecarItem struct {
	ID   string `json:"id"`
	Path string `json:"path,omitempty"`
	Text string `json:"text,omitempty"`
}

type sidecarResponse struct {
	ID     string          `json:"id"`
	OK     bool            `json:"ok"`
	Error  string          `json:"error,omitempty"`
	Result json.RawMessage `json:"result,omitempty"`
	Ready  bool            `json:"ready,omitempty"`
}

// BatchResult 单条处理结果（ID 与请求条目一一对应）。
type BatchResult struct {
	ID     string
	OK     bool
	Error  string
	Result json.RawMessage
}

// ProbeResult python 侧依赖探测结果（缓存，避免每次状态查询都导入 onnxruntime）。
type ProbeResult struct {
	OK       bool              `json:"ok"`
	Python   string            `json:"python"`
	Packages map[string]string `json:"packages,omitempty"`
	Models   map[string]bool   `json:"models,omitempty"`
	Error    string            `json:"error,omitempty"`
	ProbedAt time.Time         `json:"probed_at"`
}

const probeTTL = 5 * time.Minute

type probeCache struct {
	mu    sync.Mutex
	value *ProbeResult
}

func (c *probeCache) get() *ProbeResult {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.value
}

func (c *probeCache) clear() {
	c.mu.Lock()
	c.value = nil
	c.mu.Unlock()
}

// Sidecar 管理单个能力对应的 Python 侧车进程：用时启动，空闲退出。
// 两把锁职责分离：mu 在批次期间持有，保护管道；stateMu 仅保护句柄与时间戳快照，不阻塞状态查询。
type Sidecar struct {
	capability string
	cfg        config.AiConfig
	getCfg     func() config.AiConfig

	mu     *semaphore.Weighted
	proc   *exec.Cmd
	stdin  io.WriteCloser
	stdout *bufio.Reader

	stateMu   sync.RWMutex
	procRef   *exec.Cmd
	startedAt time.Time
	lastUsed  time.Time
	closed    bool

	probe *probeCache
}

// NewSidecar 为单个能力创建侧车实例，使用独立的依赖探测缓存。
func NewSidecar(capability string, cfg config.AiConfig, getCfg func() config.AiConfig) *Sidecar {
	return newSidecarWithProbe(capability, cfg, getCfg, &probeCache{})
}

func newSidecarWithProbe(capability string, cfg config.AiConfig, getCfg func() config.AiConfig, cache *probeCache) *Sidecar {
	if cache == nil {
		cache = &probeCache{}
	}
	return &Sidecar{capability: capability, cfg: cfg, getCfg: getCfg, mu: semaphore.NewWeighted(1), probe: cache}
}

// currentConfig 返回当前配置快照（无提供者时退回启动期配置）。
func (s *Sidecar) currentConfig() config.AiConfig {
	if s.getCfg == nil {
		return s.cfg
	}
	return s.getCfg()
}

// resolvePython 解析侧车解释器：优先显式配置，其次工作区内的独立 venv。
func (s *Sidecar) resolvePython() string {
	if p := strings.TrimSpace(s.cfg.Python); p != "" {
		return p
	}
	var candidates []string
	if runtime.GOOS == "windows" {
		candidates = []string{filepath.Join(s.cfg.SidecarDir, ".venv", "Scripts", "python.exe")}
	} else {
		candidates = []string{filepath.Join(s.cfg.SidecarDir, ".venv", "bin", "python")}
	}
	for _, c := range candidates {
		if fi, err := os.Stat(c); err == nil && !fi.IsDir() {
			return c
		}
	}
	return "python"
}

// Installed 报告侧车代码与解释器是否就位。
func (s *Sidecar) Installed() (bool, string) {
	dir := strings.TrimSpace(s.cfg.SidecarDir)
	if dir == "" {
		return false, "AI_SIDECAR_DIR 未配置"
	}
	if fi, err := os.Stat(filepath.Join(dir, "ronin_ai")); err != nil || !fi.IsDir() {
		return false, fmt.Sprintf("侧车代码缺失: %s", filepath.Join(dir, "ronin_ai"))
	}
	py := s.resolvePython()
	if strings.ContainsAny(py, `\/`) {
		if fi, err := os.Stat(py); err != nil || fi.IsDir() {
			return false, fmt.Sprintf("python 解释器不可用: %s", py)
		}
		return true, ""
	}
	if _, err := exec.LookPath(py); err != nil {
		return false, fmt.Sprintf("python 解释器不可用: %s", py)
	}
	return true, ""
}

// Probe 探测侧车依赖（同引擎各侧车共用缓存，避免重复启动 Python 进程）。
func (s *Sidecar) Probe(ctx context.Context) *ProbeResult {
	s.probe.mu.Lock()
	defer s.probe.mu.Unlock()
	if cached := s.probe.value; cached != nil && time.Since(cached.ProbedAt) < probeTTL {
		return cached
	}

	result := s.runProbe(ctx)
	if ctx.Err() == nil {
		s.probe.value = result
	}
	return result
}

func (s *Sidecar) runProbe(ctx context.Context) *ProbeResult {
	result := &ProbeResult{Python: s.resolvePython(), ProbedAt: time.Now()}
	if ok, reason := s.Installed(); !ok {
		result.Error = reason
		return result
	}

	probeCtx, cancel := context.WithTimeout(ctx, 60*time.Second)
	defer cancel()

	cmd := exec.CommandContext(probeCtx, result.Python, "-m", "ronin_ai", "--probe")
	cmd.Dir = s.cfg.SidecarDir
	out, err := cmd.Output()
	if err != nil {
		var exitErr *exec.ExitError
		if errors.As(err, &exitErr) {
			result.Error = fmt.Sprintf("探测失败: %s", strings.TrimSpace(string(exitErr.Stderr)))
		} else {
			result.Error = fmt.Sprintf("探测失败: %v", err)
		}
		return result
	}
	if err := json.Unmarshal(out, result); err != nil {
		result.Error = fmt.Sprintf("解析探测结果失败: %v", err)
		return result
	}
	result.Python = s.resolvePython()
	result.ProbedAt = time.Now()
	return result
}

// ensureRunning 确保侧车进程存活（调用方需持有 s.mu）。
func (s *Sidecar) ensureRunning() error {
	if s.proc != nil && s.proc.Process != nil {
		return nil
	}
	if ok, reason := s.Installed(); !ok {
		return fmt.Errorf("%s 能力不可用: %s", s.capability, reason)
	}

	cmd := exec.Command(s.resolvePython(), "-m", "ronin_ai")
	cmd.Dir = s.cfg.SidecarDir
	cmd.Env = append(os.Environ(), "PYTHONUNBUFFERED=1", "PYTHONIOENCODING=utf-8")

	stdin, err := cmd.StdinPipe()
	if err != nil {
		return fmt.Errorf("创建 stdin 管道失败: %w", err)
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return fmt.Errorf("创建 stdout 管道失败: %w", err)
	}
	stderr, err := cmd.StderrPipe()
	if err != nil {
		return fmt.Errorf("创建 stderr 管道失败: %w", err)
	}
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("启动 %s 侧车失败: %w", s.capability, err)
	}
	// 侧车是长时间满载的批处理，降到前台之下，避免拖慢运维端（Northstar）的交互
	if err := yieldToInteractive(cmd.Process.Pid); err != nil {
		log.Printf("[AI:%s] 降低进程优先级失败（不影响处理）: %v", s.capability, err)
	}

	s.proc = cmd
	s.stdin = stdin
	s.stdout = bufio.NewReaderSize(stdout, 1<<20)
	now := time.Now()

	s.stateMu.Lock()
	s.procRef = cmd
	s.startedAt = now
	s.lastUsed = now
	s.stateMu.Unlock()

	go drainStderr(s.capability, stderr)
	return nil
}

// drainStderr 把侧车 stderr 转发到服务日志（模型加载、进度、错误原因）。
func drainStderr(capability string, reader io.Reader) {
	scanner := bufio.NewScanner(reader)
	scanner.Buffer(make([]byte, 64*1024), 1<<20)
	for scanner.Scan() {
		if line := strings.TrimSpace(scanner.Text()); line != "" {
			log.Printf("[AI:%s] %s", capability, line)
		}
	}
	if scanner.Err() != nil {
		_, _ = io.Copy(io.Discard, reader)
	}
}

// RunBatch 执行一个批次：确保进程存活 → 写入请求 → 读满响应。
//
// 返回的 results 可能少于 items（进程中途异常），调用方按 ID 匹配，
// 未匹配到的任务计为失败并进入重试。
func (s *Sidecar) RunBatch(ctx context.Context, params map[string]any, items []SidecarItem) ([]BatchResult, error) {
	if err := s.mu.Acquire(ctx, 1); err != nil {
		return nil, err
	}
	defer s.mu.Release(1)

	s.stateMu.RLock()
	closed := s.closed
	s.stateMu.RUnlock()
	if closed {
		return nil, fmt.Errorf("%s 侧车已关闭", s.capability)
	}
	if err := s.ensureRunning(); err != nil {
		return nil, err
	}

	expected := len(items)
	if expected == 0 {
		expected = 1 // ping 握手
	}

	results := make([]BatchResult, 0, expected)
	var batchErr error
	done := make(chan struct{})

	// 中断会清空字段，协程只使用当前批次的管道。
	stdin, reader := s.stdin, s.stdout

	go func() {
		defer close(done)
		if err := s.writeRequest(stdin, params, items); err != nil {
			batchErr = err
			return
		}
		for len(results) < expected {
			line, err := reader.ReadBytes('\n')
			if err != nil {
				batchErr = fmt.Errorf("%s 侧车读取失败: %w", s.capability, err)
				return
			}
			trimmed := strings.TrimSpace(string(line))
			if trimmed == "" {
				continue
			}
			var resp sidecarResponse
			if err := json.Unmarshal([]byte(trimmed), &resp); err != nil {
				batchErr = fmt.Errorf("%s 侧车响应格式错误: %w (原文: %.200s)", s.capability, err, trimmed)
				return
			}
			if len(items) == 0 && !resp.Ready {
				batchErr = fmt.Errorf("%s 侧车预热失败: %s", s.capability, resp.Error)
				return
			}
			results = append(results, BatchResult{
				ID:     resp.ID,
				OK:     resp.OK || resp.Ready,
				Error:  resp.Error,
				Result: resp.Result,
			})
		}
	}()

	select {
	case <-done:
		if batchErr != nil {
			s.killLocked()
			return results, batchErr
		}
		s.touch()
		return results, nil
	case <-ctx.Done():
		s.killLocked()
		<-done
		return results, fmt.Errorf("%s 批次中断: %w", s.capability, ctx.Err())
	}
}

// touch 刷新最近使用时间（空闲回收依据）。
func (s *Sidecar) touch() {
	s.stateMu.Lock()
	s.lastUsed = time.Now()
	s.stateMu.Unlock()
}

func (s *Sidecar) writeRequest(stdin io.Writer, params map[string]any, items []SidecarItem) error {
	writer := bufio.NewWriter(stdin)
	encoder := json.NewEncoder(writer)
	encoder.SetEscapeHTML(false)

	if params == nil {
		params = map[string]any{}
	}
	// 推理设备随请求下发：侧车在建 session 时才知道自己该用哪个 provider，
	// 而它只在批处理期间存在，没有别的配置通道。
	params["device"] = s.currentConfig().Device
	if err := encoder.Encode(sidecarHeader{
		V:          sidecarProtocolVersion,
		Capability: s.capability,
		Count:      len(items),
		Params:     params,
	}); err != nil {
		return fmt.Errorf("写入侧车请求头失败: %w", err)
	}
	for i, item := range items {
		payload := item
		if payload.ID == "" {
			payload.ID = fmt.Sprintf("%d", i)
		}
		if err := encoder.Encode(payload); err != nil {
			return fmt.Errorf("写入侧车请求条目失败: %w", err)
		}
	}
	if err := writer.Flush(); err != nil {
		return fmt.Errorf("刷新侧车请求失败: %w", err)
	}
	return nil
}

func (s *Sidecar) reapIdle() {
	// 批次持有会话锁；执行中的模型不属于空闲进程。
	if !s.mu.TryAcquire(1) {
		return
	}
	defer s.mu.Release(1)
	idle := s.currentConfig().IdleTimeout
	if idle <= 0 {
		idle = 120 * time.Second
	}
	s.stateMu.RLock()
	idleFor := time.Since(s.lastUsed)
	s.stateMu.RUnlock()
	if s.proc != nil && idleFor >= idle {
		s.stopLocked()
		log.Printf("[AI:%s] 空闲 %s，退出侧车释放内存", s.capability, idleFor.Truncate(time.Second))
	}
}

// Stop 结束侧车进程（空闲回收 / 运维端（Northstar）“释放模型”）。
//
// 先终止进程打断批次，再取得会话锁清理句柄与管道。
func (s *Sidecar) Stop() {
	s.stateMu.RLock()
	proc := s.procRef
	s.stateMu.RUnlock()
	if proc != nil {
		taskengine.KillProcessTree(proc)
		_ = s.mu.Acquire(context.Background(), 1)
		if s.proc == proc {
			s.proc, s.stdin, s.stdout = nil, nil, nil
			s.clearProcRef(proc)
			_ = proc.Wait()
		}
		s.mu.Release(1)
	}
}

// Shutdown 永久关闭该侧车（服务退出时调用）。
func (s *Sidecar) Shutdown() {
	s.stateMu.Lock()
	s.closed = true
	s.stateMu.Unlock()

	_ = s.mu.Acquire(context.Background(), 1)
	s.stopLocked()
	s.mu.Release(1)
}

func (s *Sidecar) stopLocked() {
	if s.proc == nil {
		return
	}
	proc, stdin := s.proc, s.stdin
	s.proc, s.stdin, s.stdout = nil, nil, nil
	s.clearProcRef(proc)

	if stdin != nil {
		_ = stdin.Close()
	}
	if proc.Process == nil {
		return
	}

	done := make(chan struct{})
	go func() {
		_ = proc.Wait()
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		taskengine.KillProcessTree(proc)
		<-done
	}
}

func (s *Sidecar) killLocked() {
	if s.proc == nil {
		return
	}
	proc := s.proc
	s.proc, s.stdin, s.stdout = nil, nil, nil
	s.clearProcRef(proc)
	taskengine.KillProcessTree(proc)
	_ = proc.Wait()
}

func (s *Sidecar) clearProcRef(proc *exec.Cmd) {
	s.stateMu.Lock()
	if s.procRef == proc {
		s.procRef = nil
	}
	s.stateMu.Unlock()
}

// SidecarProcessState 描述侧车进程的轻量运行与空闲状态快照。
type SidecarProcessState struct {
	Capability   string     `json:"capability"`
	Running      bool       `json:"running"`
	PID          int        `json:"pid"`
	StartedAt    *time.Time `json:"started_at"`
	LastUsedAt   *time.Time `json:"last_used_at"`
	IdleSeconds  int        `json:"idle_seconds"`
	IdleTimeoutS int        `json:"idle_timeout_seconds"`
}

// SidecarState 在进程状态之上叠加 Python 环境探测与缺失模型信息。
type SidecarState struct {
	SidecarProcessState
	Python        string   `json:"python"`
	ProbeOK       bool     `json:"probe_ok"`
	ProbeError    string   `json:"probe_error,omitempty"`
	MissingModels []string `json:"missing_models,omitempty"`
}

// ProcessState 只读进程快照，不获取会话锁或执行依赖探测。
func (s *Sidecar) ProcessState() SidecarProcessState {
	state := SidecarProcessState{
		Capability:   s.capability,
		IdleTimeoutS: int(s.currentConfig().IdleTimeout.Seconds()),
	}

	s.stateMu.RLock()
	if proc := s.procRef; proc != nil && proc.Process != nil {
		state.Running = true
		state.PID = proc.Process.Pid
		started, used := s.startedAt, s.lastUsed
		state.StartedAt = &started
		state.LastUsedAt = &used
		state.IdleSeconds = int(time.Since(used).Seconds())
	}
	s.stateMu.RUnlock()
	return state
}

// State 汇总侧车进程快照与 Python 依赖探测结果（复用 5 分钟探测缓存）。
func (s *Sidecar) State(ctx context.Context) SidecarState {
	state := SidecarState{SidecarProcessState: s.ProcessState(), Python: s.resolvePython()}
	if probe := s.Probe(ctx); probe != nil {
		state.ProbeOK = probe.OK
		state.ProbeError = probe.Error
		if probe.Python != "" {
			state.Python = probe.Python
		}
		for model, ok := range probe.Models {
			if !ok {
				state.MissingModels = append(state.MissingModels, model)
			}
		}
	}
	return state
}

// Warm 主动拉起侧车（运维端（Northstar）“启动模型”，用于预热或验证依赖）。
func (s *Sidecar) Warm(ctx context.Context) error {
	_, err := s.RunBatch(ctx, nil, nil)
	return err
}
