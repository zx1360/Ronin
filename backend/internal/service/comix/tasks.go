package comix

// 异步漫画任务托管：经 taskengine 调度 comix CLI，并与同步写操作共用 MutationMu。

import (
	"errors"

	"monarch/internal/config"
	"monarch/internal/service/taskengine"
)

// Manager 托管异步 comix CLI 任务（单任务最多保留 500 行日志，保留 30 条已完成历史）。
var Manager = taskengine.NewManager(500, 30)

// Start 异步提交一次 comix CLI 任务；经 MutationMu 按提交顺序排队执行，响应 ok=false 时标记任务失败并保留 Result。
func Start(name, cmd string, rest ...string) (*taskengine.Task, error) {
	if ok, msg := Available(); !ok {
		return nil, errors.New(msg)
	}
	return Manager.Start(taskengine.Spec{
		Guard: &MutationMu,
		Name:  name,
		Exe:   PythonExecutable(),
		Args:  BuildArgs(cmd, rest...),
		Dir:   config.ComixConf.Root,
		Env:   cliEnv(),
		Parse: parseTaskResult,
	})
}

func parseTaskResult(stdout, stderr string, exitCode int, runErr error) (any, error) {
	result, err := parseOutput(stdout, stderr, exitCode, runErr)
	if err != nil {
		return nil, err
	}
	if !result.OK {
		message := result.Error
		if message == "" {
			message = "漫画任务未成功完成"
		}
		return result, errors.New(message)
	}
	return result, nil
}
