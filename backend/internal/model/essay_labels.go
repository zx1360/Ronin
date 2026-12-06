package model

// 随笔标签树模型约束与默认隐藏根标签常量（跨端共享 UUID）。

import (
	"fmt"
	"strings"

	"github.com/google/uuid"
)

const (
	// HiddenEssayLabelID 跨端固定的“隐藏”根标签 UUID，其子树不参与 AI 近期回顾。
	HiddenEssayLabelID   = "00000000-0000-4000-8000-000000000001"
	HiddenEssayLabelName = "隐藏"
	// EssaySchemaVersion 当前服务端支持的最高随笔同步 schema 版本（v3 分离正文与标签更新时间）。
	EssaySchemaVersion = 3
)

// EssaySchemaFor 协商客户端声明版本与服务端最高版本之间的有效随笔同步 schema（最低 v2）。
func EssaySchemaFor(requested int) int {
	return min(EssaySchemaVersion, max(2, requested))
}

// IsHiddenRoot 报告标签是否为“隐藏”根节点（匹配固定 UUID 或顶层同名“隐藏”标签）。
func (l EssayLabel) IsHiddenRoot() bool {
	return l.ID.String() == HiddenEssayLabelID || (l.Name == HiddenEssayLabelName && l.ParentID == nil)
}

// EnsureHiddenEssayLabel 确保标签列表中始终包含默认隐藏根标签。
func EnsureHiddenEssayLabel(labels []EssayLabel) []EssayLabel {
	for _, label := range labels {
		if label.IsHiddenRoot() {
			return labels
		}
	}
	return append(labels, EssayLabel{ID: uuid.MustParse(HiddenEssayLabelID), Name: HiddenEssayLabelName})
}

// ValidateEssayLabels 校验随笔标签的 ID/名称非空且唯一、隐藏根不可移位且父子关系无环。
func ValidateEssayLabels(labels []EssayLabel) error {
	byID := make(map[uuid.UUID]EssayLabel, len(labels))
	for _, label := range labels {
		if _, exists := byID[label.ID]; exists || label.ID == uuid.Nil || strings.TrimSpace(label.Name) == "" {
			return fmt.Errorf("标签 ID 重复或缺少 ID/名称")
		}
		if label.ID.String() == HiddenEssayLabelID && (label.Name != HiddenEssayLabelName || label.ParentID != nil) {
			return fmt.Errorf("隐藏标签必须保留在根级")
		}
		byID[label.ID] = label
	}
	for _, label := range labels {
		seen := map[uuid.UUID]bool{label.ID: true}
		for parent := label.ParentID; parent != nil; {
			if seen[*parent] {
				return fmt.Errorf("标签不能循环嵌套")
			}
			item, exists := byID[*parent]
			if !exists {
				return fmt.Errorf("上级标签不存在")
			}
			seen[*parent] = true
			parent = item.ParentID
		}
	}
	return nil
}

// HiddenEssayLabelIDs 返回隐藏根节点及其整棵子树的标签 ID 集合（含顶层同名“隐藏”标签）。
func HiddenEssayLabelIDs(labels []EssayLabel) map[string]bool {
	byID := make(map[string]EssayLabel, len(labels))
	hidden := map[string]bool{HiddenEssayLabelID: true}
	for _, label := range labels {
		byID[label.ID.String()] = label
		if label.IsHiddenRoot() {
			hidden[label.ID.String()] = true
		}
	}
	for _, label := range labels {
		seen := map[string]bool{}
		for id := label.ID.String(); id != "" && !seen[id]; {
			if hidden[id] {
				hidden[label.ID.String()] = true
				break
			}
			seen[id] = true
			item := byID[id]
			if item.ParentID == nil {
				break
			}
			id = item.ParentID.String()
		}
	}
	return hidden
}
