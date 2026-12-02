package repository_test

// 用户数据跨端同步契约测试，校验 base_cursor 冲突拒绝、逐行合并用例与 FlexTime 往返约束。

import (
	"encoding/json"
	"errors"
	"os"
	"reflect"
	"testing"
	"time"

	"monarch/internal/model"
	"monarch/internal/repository/data_repo"
	"monarch/internal/service/db"
)

func TestOnlineSyncRejectsStaleSnapshotAtomically(t *testing.T) {
	const id = "00000000-0000-4000-8000-999999999991"
	t.Cleanup(func() {
		ctx, cancel := db.GetDefaultCtx()
		defer cancel()
		for _, query := range []string{"DELETE FROM essay_labels WHERE id=?", "DELETE FROM user_data_changes WHERE row_id=?"} {
			if _, err := db.Exec(ctx, query, id); err != nil {
				t.Error(err)
			}
		}
	})
	read := func() map[string]any {
		t.Helper()
		data, err := data_repo.ReadSync("essay", 0)
		if err != nil {
			t.Fatal(err)
		}
		return data
	}
	before := read()
	base := before["cursor"].(int64)
	var row model.EssayLabel
	if err := json.Unmarshal([]byte(`{"id":"`+id+`","name":"在线版本","updated_at":"2026-01-01T00:00:00Z"}`), &row); err != nil {
		t.Fatal(err)
	}
	data := data_repo.SyncData{SyncVersion: 2, BaseCursor: &base, Labels: []model.EssayLabel{row}}
	if err := data_repo.MergeSync("essay", data); err != nil {
		t.Fatal(err)
	}
	accepted := read()
	row.Name = "过期页面的新输入"
	row.UpdatedAt = model.FlexTime(time.Now())
	data.Labels = []model.EssayLabel{row}
	data.Tombstones = []data_repo.Tombstone{{Collection: "labels", ID: id, UpdatedAt: model.FlexTime(time.Now().Add(time.Second))}}
	if err := data_repo.MergeSync("essay", data); !errors.Is(err, data_repo.ErrSyncConflict) {
		t.Fatalf("过期快照没有被拒绝: %v", err)
	}
	if !reflect.DeepEqual(accepted, read()) {
		t.Fatal("冲突后数据、删除标记或游标发生变化")
	}
	// 离线端不携带 base_cursor 快照前提，仍按既有逐行合并协议写入。
	data.BaseCursor, data.Tombstones = nil, nil
	if err := data_repo.MergeSync("essay", data); err != nil {
		t.Fatal(err)
	}
}

func TestUserDataContract(t *testing.T) {
	raw, err := os.ReadFile("../../data/contracts/user_data.json")
	if err != nil {
		t.Fatal(err)
	}
	var fixture struct {
		ID    string `json:"id"`
		Cases []struct {
			Name     string             `json:"name"`
			Server   data_repo.SyncData `json:"server"`
			Client   data_repo.SyncData `json:"client"`
			Expected *model.EssayLabel  `json:"expected"`
		} `json:"merge_cases"`
		Calendar []string `json:"calendar_dates"`
		Instants []string `json:"instants"`
	}
	if err := json.Unmarshal(raw, &fixture); err != nil {
		t.Fatal(err)
	}
	clear := func() {
		t.Helper()
		ctx, cancel := db.GetDefaultCtx()
		defer cancel()
		for _, query := range []string{"DELETE FROM essay_labels WHERE id=?", "DELETE FROM user_data_changes WHERE row_id=?"} {
			if _, err := db.Exec(ctx, query, fixture.ID); err != nil {
				t.Fatal(err)
			}
		}
	}
	t.Cleanup(clear)
	for _, tc := range fixture.Cases {
		t.Run(tc.Name, func(t *testing.T) {
			clear()
			for _, data := range []data_repo.SyncData{tc.Server, tc.Client} {
				if err := data_repo.MergeSync("essay", data); err != nil {
					t.Fatal(err)
				}
			}
			result, err := data_repo.ReadSync("essay", 0)
			if err != nil {
				t.Fatal(err)
			}
			var found map[string]any
			for _, row := range result["labels"].([]map[string]any) {
				if row["id"] == fixture.ID {
					found = row
				}
			}
			if tc.Expected == nil {
				if found != nil {
					t.Fatal("删除标记未生效")
				}
			} else if found == nil || found["name"] != tc.Expected.Name || !found["updated_at"].(model.FlexTime).Time().Equal(tc.Expected.UpdatedAt.Time()) {
				t.Fatalf("合并结果不符: %v", found)
			}
			cursor := result["cursor"].(int64)
			if err := data_repo.MergeSync("essay", tc.Client); err != nil {
				t.Fatal(err)
			}
			repeated, err := data_repo.ReadSync("essay", cursor)
			if err != nil || repeated["cursor"] != cursor {
				t.Fatalf("重复提交推进了游标: %v / %v", repeated, err)
			}
			if _, err := data_repo.ReadSync("essay", cursor+1); !errors.Is(err, data_repo.ErrInvalidSyncCursor) {
				t.Fatal("无效游标未拒绝")
			}
		})
	}
	t.Run("整批失败回滚", func(t *testing.T) {
		clear()
		before, err := data_repo.ReadSync("essay", 0)
		if err != nil {
			t.Fatal(err)
		}
		valid := fixture.Cases[0].Client.Labels[0]
		invalid := valid
		invalid.ID[15]++
		invalid.Name = ""
		err = data_repo.MergeSync("essay", data_repo.SyncData{SyncVersion: 2, Labels: []model.EssayLabel{valid, invalid}})
		if err == nil {
			t.Fatal("无效批次未拒绝")
		}
		after, err := data_repo.ReadSync("essay", 0)
		if err != nil || !reflect.DeepEqual(before, after) {
			t.Fatal("无效批次部分提交了数据或游标")
		}
	})
	for _, text := range append(fixture.Calendar, fixture.Instants...) {
		var value model.FlexTime
		encoded, _ := json.Marshal(text)
		if err := json.Unmarshal(encoded, &value); err != nil {
			t.Fatal(err)
		}
		encoded, _ = json.Marshal(value)
		var roundtrip model.FlexTime
		if err := json.Unmarshal(encoded, &roundtrip); err != nil || !roundtrip.Time().Equal(value.Time()) {
			t.Fatalf("时间往返失真: %s", text)
		}
	}
	for _, text := range fixture.Calendar {
		var value model.FlexTime
		encoded, _ := json.Marshal(text)
		_ = json.Unmarshal(encoded, &value)
		if value.Time().UTC().Format(time.DateOnly) != text[:10] {
			t.Fatalf("日历日漂移: %s", text)
		}
	}
}

func TestBookletRecordConflictDeletesLiveRow(t *testing.T) {
	const (
		styleID  = "00000000-0000-4000-8000-999999999981"
		winnerID = "00000000-0000-4000-8000-999999999982"
		loserID  = "00000000-0000-4000-8000-999999999983"
		taskID   = "00000000-0000-4000-8000-999999999984"
	)
	t.Cleanup(func() {
		ctx, cancel := db.GetDefaultCtx()
		defer cancel()
		for _, q := range []string{
			"DELETE FROM booklet_records WHERE id IN (?, ?)",
			"DELETE FROM booklet_styles WHERE id = ?",
			"DELETE FROM user_data_changes WHERE row_id IN (?, ?, ?)",
		} {
			switch q {
			case "DELETE FROM booklet_styles WHERE id = ?":
				_, _ = db.Exec(ctx, q, styleID)
			case "DELETE FROM booklet_records WHERE id IN (?, ?)":
				_, _ = db.Exec(ctx, q, winnerID, loserID)
			default:
				_, _ = db.Exec(ctx, q, styleID, winnerID, loserID)
			}
		}
	})

	var initial data_repo.SyncData
	if err := json.Unmarshal([]byte(`{
		"sync_version": 2,
		"styles": [{"id":"`+styleID+`","start_date":"2026-01-01","tasks":[{"id":"`+taskID+`","title":"早起","description":"","image":""}],"updated_at":"2026-01-01T01:00:00Z"}],
		"records": [
			{"id":"`+loserID+`","style_id":"`+styleID+`","date":"2026-01-02","message":"旧","task_completion":{"`+taskID+`":true},"updated_at":"2026-01-02T01:00:00Z"},
			{"id":"`+winnerID+`","style_id":"`+styleID+`","date":"2026-01-03","message":"新","task_completion":{"`+taskID+`":true},"updated_at":"2026-01-03T05:00:00Z"}
		]
	}`), &initial); err != nil {
		t.Fatal(err)
	}
	if err := data_repo.MergeSync("booklet", initial); err != nil {
		t.Fatal(err)
	}
	// loserID 改到 2026-01-03 但时间戳早于 winnerID：应被删除并写 tombstone，不得残留活行。
	var conflict data_repo.SyncData
	if err := json.Unmarshal([]byte(`{
		"sync_version": 2,
		"records": [
			{"id":"`+loserID+`","style_id":"`+styleID+`","date":"2026-01-03","message":"冲突败者","task_completion":{"`+taskID+`":false},"updated_at":"2026-01-03T02:00:00Z"}
		]
	}`), &conflict); err != nil {
		t.Fatal(err)
	}
	if err := data_repo.MergeSync("booklet", conflict); err != nil {
		t.Fatal(err)
	}
	var count int
	if err := db.Read().QueryRow(`SELECT COUNT(*) FROM booklet_records WHERE id = ?`, loserID).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatalf("冲突落败的打卡记录仍残留活行: count=%d", count)
	}
}

func TestHiddenEssayLabelTrackedInChanges(t *testing.T) {
	var tracked int
	if err := db.Read().QueryRow(
		`SELECT COUNT(*) FROM user_data_changes WHERE module='essay' AND collection='labels' AND row_id=? AND deleted=0`,
		model.HiddenEssayLabelID,
	).Scan(&tracked); err != nil {
		t.Fatal(err)
	}
	if tracked != 1 {
		t.Fatalf("隐藏根标签未写入 user_data_changes: tracked=%d", tracked)
	}
}
