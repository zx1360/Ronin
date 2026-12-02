package ops_handler

// 验证界面偏好保存接口不会覆盖由 AI 控制接口独占维护的 ai_paused 状态。

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"

	"github.com/gin-gonic/gin"

	"monarch/internal/config"
)

func TestUpdateSettingsDoesNotOverwriteAiPaused(t *testing.T) {
	gin.SetMode(gin.TestMode)
	s := config.NewOpsStore(filepath.Join(t.TempDir(), "ops_web.json"))
	paused := false
	if err := s.Update(config.OpsSettings{AiPaused: &paused}); err != nil {
		t.Fatal(err)
	}
	SetStore(s)
	t.Cleanup(func() { SetStore(nil) })

	r := gin.New()
	r.PUT("/API/ops/local/settings", UpdateSettings)

	body := bytes.NewBufferString(`{"auto_refresh_seconds":15,"ai_paused":true}`)
	req := httptest.NewRequest(http.MethodPut, "/API/ops/local/settings", body)
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	r.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("status=%d body=%s", rec.Code, rec.Body.String())
	}
	snap := s.Snapshot()
	if snap.AutoRefreshSeconds == nil || *snap.AutoRefreshSeconds != 15 {
		t.Fatalf("auto_refresh_seconds 未更新: %+v", snap.AutoRefreshSeconds)
	}
	if snap.AiPaused == nil || *snap.AiPaused != false {
		t.Fatalf("ai_paused 被偏好接口覆盖: %+v", snap.AiPaused)
	}
}
