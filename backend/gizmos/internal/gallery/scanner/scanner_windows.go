//go:build windows

package scanner

// Windows 平台的文件创建时间提取实现（读取 Win32FileAttributeData.CreationTime）。

import (
	"os"
	"syscall"
	"time"
)

func getCreationTime(stat os.FileInfo) time.Time {
	if sys := stat.Sys(); sys != nil {
		if winStat, ok := sys.(*syscall.Win32FileAttributeData); ok {
			nsec := winStat.CreationTime.Nanoseconds()
			return time.Unix(0, nsec)
		}
	}
	return stat.ModTime()
}
