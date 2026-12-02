package config

// 管理 AI 运行时可调参数的持久化存储（ai_config.json），并提供同包共享的原子 JSON 落盘与范围校验。

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// RuntimeConfig AI 处理层的运行时可调项。指针字段表示"本次请求未涉及该项"，
// 用于界面上的局部更新；文件里读到的值一律已填充为具体数值。
type RuntimeConfig struct {
	IdleTimeoutSeconds *int      `json:"idle_timeout_seconds,omitempty"`
	JobTimeoutSeconds  *int      `json:"job_timeout_seconds,omitempty"`
	BatchSize          *int      `json:"batch_size,omitempty"`
	MaxAttempts        *int      `json:"max_attempts,omitempty"`
	Device             *string   `json:"device,omitempty"`            // auto / cpu
	AutoCapabilities   *[]string `json:"auto_capabilities,omitempty"` // 入库后自动执行的能力
	VLMModel           *string   `json:"vlm_model,omitempty"`         // 标注/对话选定的模型；空 = 尚未选定
}

// ConfigStore 并发安全地读写 ai_config.json 中的 AI 运行时可调配置。
type ConfigStore struct {
	path     string
	defaults AiConfig
	mu       sync.RWMutex
	runtime  RuntimeConfig
}

const (
	minIdleSeconds = 5
	maxIdleSeconds = 86400
	minJobSeconds  = 30
	maxJobSeconds  = 86400
	minBatchSize   = 1
	maxBatchSize   = 512
	minMaxAttempts = 1
	maxMaxAttempts = 20
)

// NewConfigStore 构造存储；defaults 用于填充配置文件中缺失的项。
func NewConfigStore(path string, defaults AiConfig) *ConfigStore {
	s := &ConfigStore{path: path, defaults: defaults}
	s.runtime = defaultRuntime(defaults)
	return s
}

// Load 读取磁盘上的配置；文件不存在时写入一份完整默认值，便于用户直接查看与备份。
func (s *ConfigStore) Load() error {
	s.mu.Lock()
	defer s.mu.Unlock()

	s.runtime = defaultRuntime(s.defaults)

	raw, err := os.ReadFile(s.path)
	if err != nil {
		if !errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("读取 AI 配置文件失败: %w", err)
		}
		return s.saveLocked()
	}

	// 读取 saveLocked 写出的 runtime 包装，也接受手动维护的平铺配置。
	var file struct {
		RuntimeConfig
		Runtime *RuntimeConfig `json:"runtime"`
	}
	if err := json.Unmarshal(raw, &file); err != nil {
		return fmt.Errorf("解析 AI 配置文件失败 (%s): %w", s.path, err)
	}
	runtime := file.RuntimeConfig
	if file.Runtime != nil {
		runtime = *file.Runtime
	}
	if err := applyRuntime(&s.runtime, runtime); err != nil {
		return fmt.Errorf("AI 配置文件取值非法 (%s): %w", s.path, err)
	}
	return nil
}

// Snapshot 返回当前运行时配置的副本（可安全并发读取）。
func (s *ConfigStore) Snapshot() RuntimeConfig {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return cloneRuntime(s.runtime)
}

// Update 应用一次局部更新并落盘；失败时内存与文件都保持原值。
func (s *ConfigStore) Update(update RuntimeConfig) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	next := cloneRuntime(s.runtime)
	if err := applyRuntime(&next, update); err != nil {
		return err
	}
	previous := s.runtime
	s.runtime = next
	if err := s.saveLocked(); err != nil {
		s.runtime = previous
		return err
	}
	return nil
}

// ApplyTo 把运行时项覆盖到 AI 配置上（进程启动时装载一次）。
func (s *ConfigStore) ApplyTo(cfg *AiConfig) {
	snapshot := s.Snapshot()
	applySnapshotTo(cfg, snapshot)
}

func (s *ConfigStore) saveLocked() error {
	return saveJSON(s.path, "AI 配置", struct {
		Runtime RuntimeConfig `json:"runtime"`
	}{Runtime: s.runtime})
}

// 同目录暂存后替换，避免中断留下半截 JSON。
func saveJSON(path, label string, value any) error {
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		return fmt.Errorf("创建%s目录失败: %w", label, err)
	}
	raw, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return fmt.Errorf("序列化%s失败: %w", label, err)
	}

	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, append(raw, '\n'), 0644); err != nil {
		return fmt.Errorf("写入%s失败: %w", label, err)
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return fmt.Errorf("保存%s失败: %w", label, err)
	}
	return nil
}

// Path 返回底层配置文件路径。
func (s *ConfigStore) Path() string { return s.path }

func defaultRuntime(cfg AiConfig) RuntimeConfig {
	idle := int(cfg.IdleTimeout.Seconds())
	job := int(cfg.JobTimeout.Seconds())
	device := cfg.Device
	autoCaps := append([]string{}, cfg.AutoCaps...)
	model := ""
	return RuntimeConfig{
		IdleTimeoutSeconds: &idle,
		JobTimeoutSeconds:  &job,
		BatchSize:          intPtr(cfg.BatchSize),
		MaxAttempts:        intPtr(cfg.MaxAttempts),
		Device:             &device,
		AutoCapabilities:   &autoCaps,
		VLMModel:           &model,
	}
}

func applyRuntime(dst *RuntimeConfig, update RuntimeConfig) error {
	if err := validateRuntime(update); err != nil {
		return err
	}
	copyRuntimeFields(dst, update)
	return nil
}

func copyRuntimeFields(dst *RuntimeConfig, src RuntimeConfig) {
	if src.IdleTimeoutSeconds != nil {
		dst.IdleTimeoutSeconds = intPtr(*src.IdleTimeoutSeconds)
	}
	if src.JobTimeoutSeconds != nil {
		dst.JobTimeoutSeconds = intPtr(*src.JobTimeoutSeconds)
	}
	if src.BatchSize != nil {
		dst.BatchSize = intPtr(*src.BatchSize)
	}
	if src.MaxAttempts != nil {
		dst.MaxAttempts = intPtr(*src.MaxAttempts)
	}
	if src.Device != nil {
		device := strings.ToLower(strings.TrimSpace(*src.Device))
		dst.Device = &device
	}
	if src.AutoCapabilities != nil {
		caps := append([]string{}, (*src.AutoCapabilities)...)
		dst.AutoCapabilities = &caps
	}
	if src.VLMModel != nil {
		model := strings.TrimSpace(*src.VLMModel)
		dst.VLMModel = &model
	}
}

type intRange struct {
	key      string
	value    *int
	min, max int
}

func validateIntRanges(items []intRange) error {
	for _, item := range items {
		if item.value == nil {
			continue
		}
		if *item.value < item.min || *item.value > item.max {
			return fmt.Errorf("%s 超出范围 %d-%d", item.key, item.min, item.max)
		}
	}
	return nil
}

func validateRuntime(update RuntimeConfig) error {
	if err := validateIntRanges([]intRange{
		{"idle_timeout_seconds", update.IdleTimeoutSeconds, minIdleSeconds, maxIdleSeconds},
		{"job_timeout_seconds", update.JobTimeoutSeconds, minJobSeconds, maxJobSeconds},
		{"batch_size", update.BatchSize, minBatchSize, maxBatchSize},
		{"max_attempts", update.MaxAttempts, minMaxAttempts, maxMaxAttempts},
	}); err != nil {
		return err
	}
	if update.Device != nil {
		switch strings.ToLower(strings.TrimSpace(*update.Device)) {
		case "auto", "cpu":
		default:
			return fmt.Errorf("device 只支持 auto / cpu")
		}
	}
	return nil
}

func applySnapshotTo(cfg *AiConfig, runtime RuntimeConfig) {
	if runtime.IdleTimeoutSeconds != nil {
		cfg.IdleTimeout = seconds(*runtime.IdleTimeoutSeconds)
	}
	if runtime.JobTimeoutSeconds != nil {
		cfg.JobTimeout = seconds(*runtime.JobTimeoutSeconds)
	}
	if runtime.BatchSize != nil {
		cfg.BatchSize = *runtime.BatchSize
	}
	if runtime.MaxAttempts != nil {
		cfg.MaxAttempts = *runtime.MaxAttempts
	}
	if runtime.Device != nil {
		cfg.Device = *runtime.Device
	}
	if runtime.AutoCapabilities != nil {
		cfg.AutoCaps = append([]string{}, (*runtime.AutoCapabilities)...)
	}
}

func cloneRuntime(src RuntimeConfig) RuntimeConfig {
	var dst RuntimeConfig
	copyRuntimeFields(&dst, src)
	return dst
}

func intPtr(v int) *int { return &v }

func seconds(v int) time.Duration { return time.Duration(v) * time.Second }
