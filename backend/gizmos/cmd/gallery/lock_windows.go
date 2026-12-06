//go:build windows

package main

// Windows 平台基于 LockFileEx 的非阻塞文件独占锁实现。

import (
	"os"

	"golang.org/x/sys/windows"
)

func tryLock(file *os.File) error {
	var offset windows.Overlapped
	return windows.LockFileEx(windows.Handle(file.Fd()),
		windows.LOCKFILE_EXCLUSIVE_LOCK|windows.LOCKFILE_FAIL_IMMEDIATELY, 0, 1, 0, &offset)
}
