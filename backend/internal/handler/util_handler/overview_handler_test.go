package util_handler

// 测试目录用量缓存的首读待统计状态、并发读取一致性以及 TTL 过期后的异步刷新。

import (
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func TestDirUsageCacheConcurrentAndRefresh(t *testing.T) {
	root := t.TempDir()
	file := filepath.Join(root, "file")
	if err := os.WriteFile(file, []byte("abc"), 0o644); err != nil {
		t.Fatal(err)
	}
	if usage := getCachedDirUsage(root); !usage.Pending {
		t.Fatal("首次访问应立即返回待统计状态")
	}
	initialDeadline := time.Now().Add(3 * time.Second)
	for getCachedDirUsage(root).Pending {
		if time.Now().After(initialDeadline) {
			t.Fatal("首次异步统计未完成")
		}
		time.Sleep(time.Millisecond)
	}
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if usage := getCachedDirUsage(root); !usage.Exists || usage.Files != 1 || usage.Bytes != 3 {
				t.Errorf("并发首读统计不完整: %+v", usage)
			}
		}()
	}
	wg.Wait()
	if err := os.WriteFile(file, []byte("abcdef"), 0o644); err != nil {
		t.Fatal(err)
	}
	if usage := getCachedDirUsage(root); usage.Bytes != 3 {
		t.Fatal("缓存未过期时发生了扫描")
	}
	usageCacheMu.Lock()
	usageCache[dirUsageKey{root: root}].updatedAt = time.Now().Add(-2 * usageCacheTTL)
	usageCacheMu.Unlock()
	if usage := getCachedDirUsage(root); usage.Bytes != 3 {
		t.Fatal("过期访问应立即返回现有快照")
	}
	deadline := time.Now().Add(3 * time.Second)
	for getCachedDirUsage(root).Bytes != 6 {
		if time.Now().After(deadline) {
			t.Fatal("过期统计没有异步刷新")
		}
		time.Sleep(time.Millisecond)
	}
}
