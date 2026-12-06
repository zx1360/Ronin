package model

// 时间类型兼容客户端 JSON 与 SQLite 本地时间文本。

import (
	"strings"
	"time"

	"monarch/internal/dbutil"
)

// FlexTime 包装 time.Time，JSON 侧兼容多种时间格式（客户端序列化格式不统一）。
type FlexTime time.Time

// UnmarshalJSON 将无时区输入按 UTC 解析。空串与 null 保留接收者当前值。
func (ft *FlexTime) UnmarshalJSON(data []byte) error {
	s := strings.Trim(string(data), "\"")
	if s == "null" || s == "" {
		return nil
	}

	formats := []string{
		time.RFC3339Nano,
		time.RFC3339,
		"2006-01-02T15:04:05.999999999",
		"2006-01-02T15:04:05.999999",
		"2006-01-02T15:04:05",
		"2006-01-02 15:04:05",
		"2006-01-02",
	}

	var err error
	var t time.Time
	for _, format := range formats {
		t, err = time.Parse(format, s)
		if err == nil {
			*ft = FlexTime(t)
			return nil
		}
	}
	return err
}

// MarshalJSON 以 RFC3339Nano 保留时区和精度，零值写为 null。
func (ft FlexTime) MarshalJSON() ([]byte, error) {
	t := time.Time(ft)
	if t.IsZero() {
		return []byte("null"), nil
	}
	return []byte("\"" + t.Format(time.RFC3339Nano) + "\""), nil
}

// Scan 从 SQLite 本地时间文本或 time.Time 读取时间。
func (ft *FlexTime) Scan(value any) error {
	switch v := value.(type) {
	case nil:
		*ft = FlexTime(time.Time{})
	case time.Time:
		*ft = FlexTime(v)
	case string:
		t, err := dbutil.ParseTS(v)
		if err != nil {
			return err
		}
		*ft = FlexTime(t)
	case []byte:
		t, err := dbutil.ParseTS(string(v))
		if err != nil {
			return err
		}
		*ft = FlexTime(t)
	}
	return nil
}

func (ft FlexTime) Time() time.Time { return time.Time(ft) }

// Value 将时间序列化为 SQLite 本地时间文本；零值写 NULL。
func (ft FlexTime) Value() (any, error) {
	t := time.Time(ft)
	if t.IsZero() {
		return nil, nil
	}
	return dbutil.TS(t), nil
}
