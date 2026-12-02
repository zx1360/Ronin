package ai

// Ollama VLM 图片标注、结构化 JSON 生成与流式对话接口。

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"
)

const vlmPrompt = `你是个人相册的标注助手。请用中文描述这张图片，并给出检索用关键词。
只输出 JSON，格式：{"caption":"一句话描述，不超过40字","tags":["关键词1","关键词2"]}
tags 要求 3-8 个，优先具体名词（人物、物体、场景、风格、情绪、作品名），不要"图片""照片"这类空泛词。`

type vlmResult struct {
	Caption string   `json:"caption"`
	Tags    []string `json:"tags"`
}

// ChatMessage 为发往 Ollama /api/chat 的单条消息，Images 承载 base64 编码图片。
type ChatMessage struct {
	Role    string   `json:"role"`
	Content string   `json:"content"`
	Images  []string `json:"images,omitempty"`
}

// ChatOptions 控制单次 Ollama 对话请求的上下文窗口、思考链、采样温度与显存保活时间。
type ChatOptions struct {
	NumCtx           int
	Think            bool
	Temperature      float64
	JSON             bool
	NumPredict       int
	KeepAliveSeconds int // 负数沿用服务端默认，0 表示回答完立即卸载
}

// ChatEvent 为流式对话 SSE 事件载荷，供 Ollama 流与上层对话接口共用。
type ChatEvent struct {
	Type      string `json:"type"` // thinking / delta / done / error / stats / notice / aborted
	Content   string `json:"content,omitempty"`
	Error     string `json:"error,omitempty"`
	EvalCount int    `json:"eval_count,omitempty"`
	TotalMs   int64  `json:"total_duration_ms,omitempty"`
}

const defaultTemperature = 0.7

func (o *Ollama) postJSON(ctx context.Context, path string, payload any) (*http.Response, error) {
	body, err := json.Marshal(payload)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, o.currentConfig().OllamaURL+path, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := o.client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("调用 Ollama 失败: %w", err)
	}
	if resp.StatusCode != http.StatusOK {
		detail, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
		resp.Body.Close()
		if text := strings.TrimSpace(string(detail)); text != "" {
			return nil, fmt.Errorf("Ollama 返回 %d: %s", resp.StatusCode, text)
		}
		return nil, fmt.Errorf("Ollama 返回 %d", resp.StatusCode)
	}
	return resp, nil
}

// Unload 通过 keep_alive=0 通知 Ollama 立即从显存卸载指定模型。
func (o *Ollama) Unload(ctx context.Context, model string) error {
	resp, err := o.postJSON(ctx, "/api/generate", map[string]any{
		"model":      model,
		"keep_alive": 0,
	})
	if err != nil {
		return fmt.Errorf("卸载模型失败: %w", err)
	}
	resp.Body.Close()
	return nil
}

// Generate 对单张图片执行一次 VLM 标注。
func (o *Ollama) Generate(ctx context.Context, model, imagePath string) (*vlmResult, error) {
	o.beginRequest()
	defer o.endRequest()
	if err := o.EnsureReady(ctx, model); err != nil {
		return nil, err
	}

	raw, err := os.ReadFile(imagePath)
	if err != nil {
		return nil, fmt.Errorf("读取图片失败: %w", err)
	}

	cfg := o.currentConfig()
	resp, err := o.postJSON(ctx, "/api/generate", map[string]any{
		"model":  model,
		"prompt": vlmPrompt,
		"images": []string{base64.StdEncoding.EncodeToString(raw)},
		"stream": false,
		"format": "json",
		"think":  false, // 关闭思考链，防止耗尽输出预算导致 JSON 为空
		"options": map[string]any{
			"temperature": 0.2,
			"num_predict": 256,
			"num_ctx":     cfg.OllamaVLMCTX,
		},
	})
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	var parsed struct {
		Response string `json:"response"`
		Error    string `json:"error"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&parsed); err != nil {
		return nil, fmt.Errorf("解析 Ollama 响应失败: %w", err)
	}
	if parsed.Error != "" {
		return nil, errors.New(parsed.Error)
	}

	payload := extractJSONObject(parsed.Response)
	if payload == "" {
		return nil, fmt.Errorf("VLM 未返回可解析的 JSON: %.200s", parsed.Response)
	}

	var result vlmResult
	if err := json.Unmarshal([]byte(payload), &result); err != nil {
		return nil, fmt.Errorf("解析 VLM 标注失败: %w", err)
	}
	result.Caption = strings.TrimSpace(result.Caption)

	seen := map[string]bool{}
	cleaned := make([]string, 0, len(result.Tags))
	for _, tag := range result.Tags {
		tag = strings.TrimSpace(tag)
		if tag == "" || len([]rune(tag)) > 20 || seen[tag] {
			continue
		}
		seen[tag] = true
		cleaned = append(cleaned, tag)
	}
	result.Tags = cleaned
	return &result, nil
}

// Chat 流式调用 Ollama /api/chat，通过 onEvent 逐帧推送 thinking、delta、done 或 error 事件。
func (o *Ollama) Chat(ctx context.Context, model string, messages []ChatMessage, opt ChatOptions, onEvent func(ChatEvent) error) error {
	o.beginRequest()
	defer o.endRequest()
	if err := o.EnsureReady(ctx, model); err != nil {
		return err
	}
	keepAlive := o.keepAliveSeconds(opt.KeepAliveSeconds)
	o.mu.Lock()
	o.keepAlive = time.Duration(keepAlive) * time.Second
	o.mu.Unlock()

	cfg := o.currentConfig()
	numCtx := opt.NumCtx
	if numCtx < 2048 {
		numCtx = cfg.OllamaVLMCTX
	}
	temperature := opt.Temperature
	if temperature < 0 {
		temperature = defaultTemperature
	}

	options := map[string]any{"temperature": temperature, "num_ctx": numCtx}
	payload := map[string]any{
		"model":      model,
		"messages":   messages,
		"stream":     true,
		"think":      opt.Think,
		"keep_alive": keepAlive,
		"options":    options,
	}
	if opt.JSON {
		payload["format"] = "json"
		numPredict := opt.NumPredict
		if numPredict <= 0 {
			numPredict = 1024
		}
		options["num_predict"] = numPredict
	} else if opt.NumPredict > 0 {
		options["num_predict"] = opt.NumPredict
	}

	resp, err := o.postJSON(ctx, "/api/chat", payload)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	emit := func(event ChatEvent) error {
		if onEvent == nil {
			return nil
		}
		return onEvent(event)
	}

	decoder := json.NewDecoder(resp.Body)
	for {
		var chunk struct {
			Message struct {
				Content  string `json:"content"`
				Thinking string `json:"thinking"`
			} `json:"message"`
			Done          bool   `json:"done"`
			Error         string `json:"error"`
			EvalCount     int    `json:"eval_count"`
			TotalDuration int64  `json:"total_duration"`
		}
		if err := decoder.Decode(&chunk); err != nil {
			return fmt.Errorf("读取对话流失败: %w", err)
		}
		if chunk.Error != "" {
			_ = emit(ChatEvent{Type: "error", Error: chunk.Error})
			return errors.New(chunk.Error)
		}
		if chunk.Message.Thinking != "" {
			if err := emit(ChatEvent{Type: "thinking", Content: chunk.Message.Thinking}); err != nil {
				return err
			}
		}
		if chunk.Message.Content != "" {
			if err := emit(ChatEvent{Type: "delta", Content: chunk.Message.Content}); err != nil {
				return err
			}
		}
		if chunk.Done {
			return emit(ChatEvent{
				Type:      "done",
				EvalCount: chunk.EvalCount,
				TotalMs:   chunk.TotalDuration / int64(time.Millisecond),
			})
		}
	}
}

func (o *Ollama) chatJSON(ctx context.Context, model string, messages []ChatMessage, opt ChatOptions, result any) error {
	opt.JSON = true
	var answer strings.Builder
	err := o.Chat(ctx, model, messages, opt, func(event ChatEvent) error {
		if event.Type == "delta" {
			if answer.Len()+len(event.Content) > 16<<10 {
				return errors.New("模型输出过长")
			}
			answer.WriteString(event.Content)
		}
		return nil
	})
	if err != nil {
		return err
	}
	raw := strings.TrimSpace(answer.String())
	if extracted := extractJSONObject(raw); extracted != "" {
		raw = extracted
	}
	if err := json.Unmarshal([]byte(raw), result); err != nil {
		return fmt.Errorf("模型未返回有效的 JSON: %w", err)
	}
	return nil
}

func (o *Ollama) keepAliveSeconds(override int) int {
	if override >= 0 {
		return override
	}
	return int(o.currentConfig().OllamaKeepAlive.Seconds())
}

func extractJSONObject(raw string) string {
	start := strings.Index(raw, "{")
	end := strings.LastIndex(raw, "}")
	if start < 0 || end <= start {
		return ""
	}
	return raw[start : end+1]
}
