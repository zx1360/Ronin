// Package testdb 定位测试共用的 SQLite 建表脚本并生成测试库配置。
package testdb

import (
	"path/filepath"
	"runtime"

	"monarch/internal/config"
)

// SchemaFile 返回后端 SQLite 建表脚本路径。
func SchemaFile() string {
	_, source, _, _ := runtime.Caller(0)
	return filepath.Join(filepath.Dir(source), "..", "..", "references", "db", "sqlite.sql")
}

// Config 将测试指定的数据库文件与共用建表脚本配对。
func Config(file string) config.DbConfig {
	return config.DbConfig{File: file, SchemaFile: SchemaFile()}
}
