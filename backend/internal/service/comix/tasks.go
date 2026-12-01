package comix

import (
	"errors"

	"monarch/internal/config"
	"monarch/internal/service/taskengine"
)

var Manager = taskengine.NewManager(500, 30)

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
