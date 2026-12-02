package taskengine

// 验证任务引擎的排队取消、输出内存上限、进程树中断与关闭清理。

import (
	"errors"
	"runtime"
	"strings"
	"testing"
	"time"
)

// 引擎行为测试依赖 cmd.exe 与 ping（Windows）；其它平台跳过。
func requireWindows(t *testing.T) {
	t.Helper()
	if runtime.GOOS != "windows" {
		t.Skip("任务引擎测试依赖 Windows 命令")
	}
}

// waitFor 等待任务离开 running 状态。
func waitFor(t *testing.T, m *Manager, id string, timeout time.Duration) *Task {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		task, err := m.Get(id)
		if err != nil {
			t.Fatalf("获取任务失败: %v", err)
		}
		if !active(task.Status) {
			return task
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("任务 %s 在 %s 内未结束", id, timeout)
	return nil
}

func TestQueuedCancellationAndFIFO(t *testing.T) {
	requireWindows(t)
	m := NewManager(20, 5)
	defer m.Close()
	gate := &Gate{}
	if !gate.TryLock() {
		t.Fatal("新门禁不可用")
	}
	var order []string
	var tasks []*Task
	for _, name := range []string{"first", "cancel", "last"} {
		name := name
		task, err := m.Start(Spec{
			Name: name, Guard: gate, Exe: "cmd.exe", Args: []string{"/c", "echo " + name},
			Parse: func(stdout, stderr string, code int, err error) (any, error) {
				order = append(order, strings.TrimSpace(stdout))
				return nil, err
			},
		})
		if err != nil || task.Status != StatusQueued || task.PID != 0 {
			t.Fatalf("等待任务状态错误: %+v / %v", task, err)
		}
		tasks = append(tasks, task)
	}
	if err := m.Stop(tasks[1].ID); err != nil {
		t.Fatal(err)
	}
	if canceled := waitFor(t, m, tasks[1].ID, time.Second); canceled.Status != StatusKilled || canceled.PID != 0 {
		t.Fatalf("排队任务没有立即取消: %+v", canceled)
	}
	gate.Unlock()
	for _, task := range []*Task{tasks[0], tasks[2]} {
		if result := waitFor(t, m, task.ID, 10*time.Second); result.Status != StatusFinished {
			t.Fatalf("任务没有完成: %+v", result)
		}
	}
	if strings.Join(order, ",") != "first,last" {
		t.Fatalf("没有按提交顺序执行: %v", order)
	}
}

func TestCloseCancelsWaitingTasksAndPrunesWithoutList(t *testing.T) {
	m := NewManager(20, 2)
	gate := &Gate{}
	gate.TryLock()
	defer gate.Unlock()
	for range 5 {
		if _, err := m.Start(Spec{Exe: "not-started", Guard: gate}); err != nil {
			t.Fatal(err)
		}
	}
	closed := make(chan struct{})
	go func() { m.Close(); close(closed) }()
	select {
	case <-closed:
	case <-time.After(time.Second):
		t.Fatal("关闭仍在等待共用资源")
	}
	if len(m.tasks) != 2 {
		t.Fatalf("未查询列表时历史没有裁剪: %d", len(m.tasks))
	}
}

func TestTaskOutputMemoryIsBounded(t *testing.T) {
	m := NewManager(2000, 2)
	task := &Task{}
	for range 100 {
		m.appendLog(task, "stdout", strings.Repeat("x", 16*1024))
	}
	if task.logBytes > maxLogBytes || len(task.Logs) != maxLogBytes/(16*1024) {
		t.Fatalf("日志超过字节上限: %d / %d", task.logBytes, len(task.Logs))
	}
	var output resultWriter
	raw := []byte(strings.Repeat("x", maxResultSize+1))
	if n, err := output.Write(raw); err != nil || n != len(raw) || !output.overflow || output.Len() != maxResultSize {
		t.Fatalf("结果输出没有限流并排空管道: %d / %v", n, err)
	}
}

func TestStartStreamsOutputAndFinishes(t *testing.T) {
	requireWindows(t)
	m := NewManager(50, 5)

	task, err := m.Start(Spec{
		Name:         "echo",
		Exe:          "cmd.exe",
		Args:         []string{"/c", "echo hello && echo warning 1>&2"},
		StreamStdout: true,
	})
	if err != nil {
		t.Fatalf("启动失败: %v", err)
	}

	finished := waitFor(t, m, task.ID, 20*time.Second)
	if finished.Status != StatusFinished {
		t.Fatalf("状态应为 finished，实际 %s（error=%s）", finished.Status, finished.Error)
	}
	if finished.ExitCode != nil {
		t.Fatalf("退出码为 0 时不应记录: %v", *finished.ExitCode)
	}

	var stdout, stderr bool
	for _, entry := range finished.Logs {
		if entry.Stream == "stdout" && strings.Contains(entry.Text, "hello") {
			stdout = true
		}
		if entry.Stream == "stderr" && strings.Contains(entry.Text, "warning") {
			stderr = true
		}
	}
	if !stdout || !stderr {
		t.Fatalf("stdout/stderr 未完整收集: stdout=%v stderr=%v", stdout, stderr)
	}
	if !strings.Contains(finished.Command, "cmd.exe") {
		t.Fatalf("命令行应包含可执行文件名: %q", finished.Command)
	}
}

func TestNonZeroExitIsFailure(t *testing.T) {
	requireWindows(t)
	m := NewManager(50, 5)

	task, err := m.Start(Spec{Name: "fail", Exe: "cmd.exe", Args: []string{"/c", "exit 3"}})
	if err != nil {
		t.Fatalf("启动失败: %v", err)
	}

	finished := waitFor(t, m, task.ID, 20*time.Second)
	if finished.Status != StatusFailed {
		t.Fatalf("状态应为 failed，实际 %s", finished.Status)
	}
	if finished.ExitCode == nil || *finished.ExitCode != 3 {
		t.Fatalf("应记录非零退出码 3，实际 %v", finished.ExitCode)
	}
	if !strings.Contains(finished.Error, "exit 3") {
		t.Fatalf("失败原因应包含退出码: %q", finished.Error)
	}
}

func TestParseErrorMarksFailed(t *testing.T) {
	requireWindows(t)
	m := NewManager(50, 5)

	task, err := m.Start(Spec{
		Name: "parse",
		Exe:  "cmd.exe",
		Args: []string{"/c", "echo not-json"},
		Parse: func(stdout, stderr string, exitCode int, runErr error) (any, error) {
			return nil, errors.New("输出解析失败")
		},
	})
	if err != nil {
		t.Fatalf("启动失败: %v", err)
	}

	finished := waitFor(t, m, task.ID, 20*time.Second)
	if finished.Status != StatusFailed || !strings.Contains(finished.Error, "输出解析失败") {
		t.Fatalf("解析错误应使任务失败: %s / %s", finished.Status, finished.Error)
	}
}

func TestStopKillsRunningTask(t *testing.T) {
	requireWindows(t)
	m := NewManager(50, 5)

	task, err := m.Start(Spec{
		Name: "long",
		Exe:  "cmd.exe",
		Args: []string{"/c", "ping -n 30 127.0.0.1 > NUL"},
	})
	if err != nil {
		t.Fatalf("启动失败: %v", err)
	}
	if m.ActiveCount() != 1 {
		t.Fatalf("运行中任务数应为 1，实际 %d", m.ActiveCount())
	}

	if err := m.Stop(task.ID); err != nil {
		t.Fatalf("中断失败: %v", err)
	}

	finished := waitFor(t, m, task.ID, 20*time.Second)
	if finished.Status != StatusKilled {
		t.Fatalf("状态应为 killed，实际 %s", finished.Status)
	}
	if m.ActiveCount() != 0 {
		t.Fatalf("中断后运行中任务数应为 0，实际 %d", m.ActiveCount())
	}
}

func TestCloseWaitsAndRejectsNewTasks(t *testing.T) {
	requireWindows(t)
	m := NewManager(50, 5)
	for i := 0; i < 4; i++ {
		if _, err := m.Start(Spec{Exe: "cmd.exe", Args: []string{"/c", "ping -n 30 127.0.0.1 > NUL"}}); err != nil {
			t.Fatal(err)
		}
	}
	deadline := time.Now().Add(3 * time.Second)
	for {
		started := false
		for _, task := range m.List() {
			started = started || task.PID > 0
		}
		if started {
			break
		}
		if time.Now().After(deadline) {
			m.Close()
			t.Fatal("测试子进程未启动")
		}
		time.Sleep(10 * time.Millisecond)
	}
	m.Close()
	if m.ActiveCount() != 0 {
		t.Fatal("关闭后仍有运行中的任务")
	}
	if _, err := m.Start(Spec{Exe: "cmd.exe"}); err == nil {
		t.Fatal("关闭后接受了新任务")
	}
	m.Close()
}
