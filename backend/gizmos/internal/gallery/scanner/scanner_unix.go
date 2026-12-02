//go:build !windows

package scanner

// 非 Windows 平台的文件创建时间提取实现（统一回退为文件修改时间）。

import (
	"os"
	"time"
)

func getCreationTime(stat os.FileInfo) time.Time {
	return stat.ModTime()
}
