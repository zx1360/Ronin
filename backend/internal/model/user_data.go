package model

// 随笔与积微模块的数据实体及跨端年份编解码类型。

import (
	"encoding/json"
	"fmt"
	"strconv"

	"github.com/google/uuid"
)

// FlexYear 表示跨端同步的日历年份。
type FlexYear int

// MarshalJSON 按 Android 契约输出十进制年份字符串。
func (y FlexYear) MarshalJSON() ([]byte, error) {
	return []byte(fmt.Sprintf(`"%d"`, y)), nil
}

// UnmarshalJSON 接受十进制字符串或 JSON 整数。
func (y *FlexYear) UnmarshalJSON(data []byte) error {
	var s string
	if err := json.Unmarshal(data, &s); err == nil {
		n, err := strconv.Atoi(s)
		if err != nil {
			return fmt.Errorf("无效的年份字符串: %s", s)
		}
		*y = FlexYear(n)
		return nil
	}
	var n int
	if err := json.Unmarshal(data, &n); err != nil {
		return fmt.Errorf("无效的年份值: %s", string(data))
	}
	*y = FlexYear(n)
	return nil
}

// EssayArticle 对应 essay_articles 表；v3 同步协议下 LabelsUpdatedAt 与正文 UpdatedAt 独立演进。
type EssayArticle struct {
	ID              uuid.UUID       `json:"id"`
	Date            FlexTime        `json:"date"`
	WordCount       int             `json:"word_count"`
	Content         string          `json:"content"`
	Title           string          `json:"title"`
	Imgs            []string        `json:"imgs"`
	Labels          []string        `json:"labels"`
	Messages        json.RawMessage `json:"messages"` // JSON 文本
	Mood            *string         `json:"mood"`
	CreatedAt       FlexTime        `json:"created_at"`
	UpdatedAt       FlexTime        `json:"updated_at"`
	LabelsUpdatedAt *FlexTime       `json:"labels_updated_at,omitempty"`
}

type EssayLabel struct {
	ID         uuid.UUID  `json:"id"`
	Name       string     `json:"name"`
	EssayCount int        `json:"essay_count"`
	ParentID   *uuid.UUID `json:"parent_id"`
	CreatedAt  FlexTime   `json:"created_at"`
	UpdatedAt  FlexTime   `json:"updated_at"`
}

type EssayYearSummary struct {
	Year           FlexYear        `json:"year"`
	EssayCount     int             `json:"essay_count"`
	WordCount      int             `json:"word_count"`
	MonthSummaries json.RawMessage `json:"month_summaries"` // JSON 文本
	UpdatedAt      FlexTime        `json:"updated_at"`
}

// BookletStyle 对应 booklet_styles 表的打卡方案与连续打卡统计。
type BookletStyle struct {
	ID                 uuid.UUID       `json:"id"`
	StartDate          FlexTime        `json:"start_date"`
	ValidCheckIn       int             `json:"valid_check_in"`
	FullyDone          int             `json:"fully_done"`
	LongestStreak      int             `json:"longest_streak"`
	LongestFullyStreak int             `json:"longest_fully_streak"`
	Tasks              json.RawMessage `json:"tasks"` // JSON 文本
	CreatedAt          FlexTime        `json:"created_at"`
	UpdatedAt          FlexTime        `json:"updated_at"`
}

type BookletRecord struct {
	ID             uuid.UUID       `json:"id"`
	StyleID        uuid.UUID       `json:"style_id"`
	Date           FlexTime        `json:"date"`
	Message        string          `json:"message"`
	TaskCompletion json.RawMessage `json:"task_completion"` // JSON 文本
	Mood           *string         `json:"mood"`
	CreatedAt      FlexTime        `json:"created_at"`
	UpdatedAt      FlexTime        `json:"updated_at"`
}
