package ai

// 模型仲裁：单 GPU 下同一时刻只允许一个模型在跑。前台（对话）可抢占后台；
// 后台先等待前台结束，超时后才接管，被中断方通过 [ModelLease.AbortReason] 读取原因。

import (
	"context"
	"fmt"
	"log"
	"sync"
	"time"
)

// 模型使用权优先级：前台交互可立即抢占后台批次，后台批次需等待前台结束或超时后接管。
const (
	ModelForeground = iota
	ModelBackground
)

// 变量而非常量：供单元测试压低超时。
var backgroundWaitTimeout = 5 * time.Minute

type modelSession struct {
	id        int64
	model     string
	label     string
	priority  int
	startedAt time.Time
	cancel    context.CancelFunc
	abort     string
}

// ModelLease 表示一次模型使用权租约；调用方须在推理结束后调用 Release 归还。
type ModelLease struct {
	engine  *Engine
	session *modelSession
	ctx     context.Context
	Notice  string
}

// Context 返回绑定到该租约的上下文；租约被高优先级切换或超时接管时自动取消。
func (l *ModelLease) Context() context.Context { return l.ctx }

// AbortReason 返回导致租约被抢占取消的原因（未被抢占时返回空串）。
func (l *ModelLease) AbortReason() string {
	if l == nil || l.session == nil {
		return ""
	}
	arb := &l.engine.arbiter
	arb.mu.Lock()
	defer arb.mu.Unlock()
	return l.session.abort
}

// Release 取消租约上下文并从活跃会话中注销（幂等，空接收者安全）。
func (l *ModelLease) Release() {
	if l == nil || l.session == nil || l.session.cancel == nil {
		return
	}
	l.session.cancel()
	l.engine.releaseModel(l.session.id)
}

type modelArbiter struct {
	mu         sync.Mutex
	seq        int64
	active     []*modelSession // 同模型租约共享 Ollama 已加载的模型，各自取消请求，无需切换模型。
	lastUsed   string          // 切换模型时立刻卸载上一个，避免显存争抢
	switched   bool            // 因模型切换中断过后台批次（worker 据此退回队列）
	lastSwitch string
}

// UseModel 按优先级申请指定模型的使用权；前台请求遇到不同模型时立即抢占，后台请求等待超时后再接管。
func (e *Engine) UseModel(ctx context.Context, model, label string, priority int) *ModelLease {
	ctx, cancel := context.WithCancel(ctx)
	session, notice := e.acquireModel(ctx, model, label, priority, cancel)
	if session == nil {
		cancel()
		return &ModelLease{engine: e, ctx: ctx, Notice: notice}
	}
	return &ModelLease{engine: e, session: session, ctx: ctx, Notice: notice}
}

func (e *Engine) acquireModel(
	ctx context.Context,
	model, label string,
	priority int,
	cancel context.CancelFunc,
) (*modelSession, string) {
	arb := &e.arbiter
	notice := ""

	for {
		arb.mu.Lock()
		if len(arb.active) == 0 || arb.active[0].model == model {
			arb.seq++
			session := &modelSession{
				id:        arb.seq,
				model:     model,
				label:     label,
				priority:  priority,
				startedAt: time.Now(),
				cancel:    cancel,
			}
			arb.active = append(arb.active, session)
			previous := arb.lastUsed
			arb.lastUsed = model
			arb.mu.Unlock()
			if previous != "" && previous != model {
				e.unloadModelAsync(previous)
			}
			return session, notice
		}
		victims := append([]*modelSession(nil), arb.active...)
		lead := victims[0]
		arb.mu.Unlock()

		if priority == ModelForeground {
			notice = fmt.Sprintf("已中断正在运行的%s（%s），本次改用 %s", lead.label, lead.model, model)
			bgPreempted := e.abortModelSessions(victims, fmt.Sprintf("模型已切换到 %s，本次工作被中断", model))
			log.Printf("[AI:model] %s", notice)
			if bgPreempted {
				e.recordSwitchNotice(fmt.Sprintf("%s 被中断：模型已切换到 %s，任务已退回队列", lead.label, model))
			}
			continue
		}

		select {
		case <-ctx.Done():
			return nil, notice
		case <-time.After(time.Second):
		}
		// victims 按加入顺序排列，以最早活跃租约的起始时间计时，后加入的请求不会重置计时。
		if time.Since(lead.startedAt) > backgroundWaitTimeout {
			notice = fmt.Sprintf("等待 %s 超过 %s，已接管模型使用权（改用 %s）",
				lead.model, backgroundWaitTimeout, model)
			e.abortModelSessions(victims, fmt.Sprintf("模型已被后台任务接管（%s）", model))
			log.Printf("[AI:model] %s", notice)
		}
	}
}

func (e *Engine) abortModelSessions(victims []*modelSession, reason string) bool {
	if len(victims) == 0 {
		return false
	}
	victimIDs := make(map[int64]bool, len(victims))
	for _, s := range victims {
		victimIDs[s.id] = true
	}

	arb := &e.arbiter
	arb.mu.Lock()
	var aborted []*modelSession
	kept := arb.active[:0]
	bgPreempted := false
	for _, s := range arb.active {
		if victimIDs[s.id] {
			s.abort = reason
			if s.priority == ModelBackground {
				arb.switched = true
				bgPreempted = true
			}
			aborted = append(aborted, s)
		} else {
			kept = append(kept, s)
		}
	}
	arb.active = kept
	arb.mu.Unlock()

	for _, s := range aborted {
		s.cancel()
	}
	if len(aborted) > 0 {
		e.unloadModelAsync(aborted[0].model)
	}
	return bgPreempted
}

func (e *Engine) releaseModel(sessionID int64) {
	arb := &e.arbiter
	arb.mu.Lock()
	for i, s := range arb.active {
		if s.id == sessionID {
			arb.active = append(arb.active[:i], arb.active[i+1:]...)
			break
		}
	}
	arb.mu.Unlock()
}

// 卸载使用独立超时尽力回收显存，模型接管无需等待 Ollama 完成卸载。
func (e *Engine) unloadModelAsync(model string) {
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		if err := e.ollama.Unload(ctx, model); err != nil {
			log.Printf("[AI:model] 卸载 %s 失败（不影响新模型加载）: %v", model, err)
		}
	}()
}

func (e *Engine) recordSwitchNotice(notice string) {
	arb := &e.arbiter
	arb.mu.Lock()
	arb.lastSwitch = fmt.Sprintf("%s · %s", time.Now().Format("15:04:05"), notice)
	arb.mu.Unlock()
}

// LastSwitchNotice 返回最近一次后台任务被前台模型切换中断的提示文本。
func (e *Engine) LastSwitchNotice() string {
	arb := &e.arbiter
	arb.mu.Lock()
	defer arb.mu.Unlock()
	return arb.lastSwitch
}

// ActiveModel 返回当前占用显存的模型名（无活跃会话时返回空串）。
func (e *Engine) ActiveModel() string {
	arb := &e.arbiter
	arb.mu.Lock()
	defer arb.mu.Unlock()
	if len(arb.active) == 0 {
		return ""
	}
	return arb.active[0].model
}

// TakeSwitchAbort 读取并清零“后台批次因模型切换被抢占”标记，供 worker 退回任务且不扣重试次数。
func (e *Engine) TakeSwitchAbort() bool {
	arb := &e.arbiter
	arb.mu.Lock()
	defer arb.mu.Unlock()
	switched := arb.switched
	arb.switched = false
	return switched
}
