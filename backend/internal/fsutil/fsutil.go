// Package fsutil 提供同目录暂存与替换文件的工具。
package fsutil

import (
	"crypto/rand"
	"io"
	"os"
	"path/filepath"
)

// WriteFileAtomic 写完同目录临时文件后替换目标文件。
func WriteFileAtomic(path string, data []byte, perm os.FileMode) error {
	return WriteAtomic(path, perm, func(w io.Writer) error {
		_, err := w.Write(data)
		return err
	})
}

// WriteAtomic 将编码结果直接写入临时文件，避免在内存中缓存完整派生图。
func WriteAtomic(path string, perm os.FileMode, write func(io.Writer) error) error {
	tmp := filepath.Join(filepath.Dir(path), ".ronin-"+rand.Text()+".tmp")
	file, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, perm)
	if err != nil {
		return err
	}
	defer os.Remove(tmp)
	writeErr := write(file)
	closeErr := file.Close()
	if writeErr != nil {
		return writeErr
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(tmp, path)
}
