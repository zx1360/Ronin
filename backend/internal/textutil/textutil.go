// Package textutil 提供逗号分隔文本与 Unicode 字数处理工具。
package textutil

import (
	"fmt"
	"strings"
	"unicode/utf8"
)

// SplitCSV 按逗号切分并去除空白项。
func SplitCSV(raw string) []string {
	var out []string
	for _, part := range strings.Split(raw, ",") {
		if part = strings.TrimSpace(part); part != "" {
			out = append(out, part)
		}
	}
	return out
}

// TruncateRunes 按 rune 上限安全截断文本，避免拆断多字节 UTF-8 字符。
func TruncateRunes(s string, max int) string {
	runes := []rune(s)
	if len(runes) <= max {
		return s
	}
	return string(runes[:max])
}

// CheckRunes 校验文本 rune 数量不超过 limit，超限时返回带中文标签的错误。
func CheckRunes(label, value string, limit int) error {
	if utf8.RuneCountInString(value) > limit {
		return fmt.Errorf("%s最多 %d 字", label, limit)
	}
	return nil
}
