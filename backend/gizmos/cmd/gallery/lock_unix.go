//go:build !windows

package main

// 非 Windows 平台基于 flock 的非阻塞文件独占锁实现。

import (
	"os"

	"golang.org/x/sys/unix"
)

func tryLock(file *os.File) error {
	return unix.Flock(int(file.Fd()), unix.LOCK_EX|unix.LOCK_NB)
}
