package data_handler

// 验证备份附件暂存目录按需创建，以及数据提交失败时的旧文件恢复与新增文件回滚。

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestBackupFilesStageOnlyWhenNeededAndRollback(t *testing.T) {
	parent := filepath.Join(t.TempDir(), "images")
	files := backupFiles{parent: parent}
	defer files.close()

	if err := files.commit(nil); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(parent); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("无附件写入时不应创建暂存目录: %v", err)
	}

	existing := filepath.Join(parent, "existing.jpg")
	added := filepath.Join(parent, "added.jpg")
	for _, dest := range []string{existing, added} {
		if err := files.add(dest, func(staged string) error {
			return os.WriteFile(staged, []byte("new"), 0o644)
		}); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(existing, []byte("old"), 0o644); err != nil {
		t.Fatal(err)
	}

	conflict := errors.New("stale cursor")
	if err := files.commit(func() error { return conflict }); !errors.Is(err, conflict) {
		t.Fatalf("提交失败应返回原错误: %v", err)
	}
	if data, err := os.ReadFile(existing); err != nil || string(data) != "old" {
		t.Fatalf("旧文件未恢复: %q, %v", data, err)
	}
	if _, err := os.Stat(added); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("失败后不应留下新文件: %v", err)
	}
	files.close()
	if _, err := os.Stat(files.dir); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("暂存目录未清理: %v", err)
	}
}
