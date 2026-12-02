package ai

// 模型仲裁租约测试：覆盖同模型并发共享、前台切模型抢占与空会话安全释放。

import (
	"context"
	"testing"

	"monarch/internal/config"
)

func TestModelLeaseNilSessionAbortReason(t *testing.T) {
	e := &Engine{ollama: NewOllama(config.AiConfig{OllamaURL: "http://127.0.0.1:1"}, nil)}
	fg := e.UseModel(context.Background(), "model-a", "对话", ModelForeground)
	defer fg.Release()

	bgCtx, cancel := context.WithCancel(context.Background())
	cancel()
	bg := e.UseModel(bgCtx, "model-b", "后台", ModelBackground)
	if bg.session != nil {
		t.Fatal("已取消的后台租约不应获得 session")
	}
	if got := bg.AbortReason(); got != "" {
		t.Fatalf("空 session AbortReason = %q, want empty", got)
	}
	bg.Release() // 不应 panic
}

func TestModelLeaseConcurrentSameModel(t *testing.T) {
	e := &Engine{ollama: NewOllama(config.AiConfig{OllamaURL: "http://127.0.0.1:1"}, nil)}
	l1 := e.UseModel(context.Background(), "model-a", "对话1", ModelForeground)
	l2 := e.UseModel(context.Background(), "model-a", "对话2", ModelForeground)

	if got := e.ActiveModel(); got != "model-a" {
		t.Fatalf("ActiveModel = %q, want model-a", got)
	}
	l2.Release()
	if got := e.ActiveModel(); got != "model-a" {
		t.Fatalf("释放第二个同模型租约后应仍活跃: got %q", got)
	}

	// 切换到新模型应抢占仍在运行的 l1
	l3 := e.UseModel(context.Background(), "model-b", "新对话", ModelForeground)
	if l1.Context().Err() == nil {
		t.Fatal("切换到 model-b 后 l1 应被取消")
	}
	if l1.AbortReason() == "" {
		t.Fatal("l1 应记录中断原因")
	}
	l1.Release()
	l3.Release()
	if got := e.ActiveModel(); got != "" {
		t.Fatalf("全部释放后 ActiveModel = %q, want empty", got)
	}
}
