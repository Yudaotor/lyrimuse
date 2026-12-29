package main

import (
	"fmt"
	"reflect"
	"sort"
	"testing"
	"time"
)

// 见 lyricsfillsweep.go 头注:后台补空扫描挑候选的规矩——三道硬闸(有词/人工/纯音乐)对自动、
// 手动都生效,退避只管自动,手动可以按 key 指定子集,自动有每轮上限。
func TestLyricsFillSweepCandidates(t *testing.T) {
	now := time.Now().Unix()
	day := int64(24 * 3600)
	savedCache, savedInflight := enrichCache, enrichInflight
	t.Cleanup(func() { enrichCache, enrichInflight = savedCache, savedInflight })
	enrichCache = enrichMapOf(map[string]enrichEntry{
		"a|old empty|":        {TS: now - 2*day},                            // 退避到期 → 自动也要
		"b|fresh empty|":      {TS: now - 60},                               // 刚解析过 → 自动不要,手动要
		"c|has lyrics|":       {TS: now - 2*day, Lyrics: bt("[00:01.00]x")}, // 有词 → 都不要
		"d|manual|":           {TS: now - 2*day, ManualLyrics: true},        // 人工修正 → 都不要
		"e|instrumental|":     {TS: now - 2*day, Instrumental: true},        // 确证纯音乐 → 都不要
		"f|plain only|":       {TS: now - 2*day, PlainLyrics: bt("text")},   // 只有纯文本兜底 → 仍算没词,要
		"g|inflight|":         {TS: now - 2*day},                            // 正在飞 → 这一轮跳过
		"h|old empty second|": {TS: now - 3*day},
	})
	enrichInflight = map[string]bool{"g|inflight|": true}

	got := lyricsFillSweepCandidates(lyricsFillRequest{})
	want := []string{"h|old empty second|", "a|old empty|", "f|plain only|"}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("auto: got %v, want %v", got, want)
	}

	got = lyricsFillSweepCandidates(lyricsFillRequest{manual: true, all: true})
	want = []string{"a|old empty|", "b|fresh empty|", "f|plain only|", "h|old empty second|"}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("manual all: got %v, want %v", got, want)
	}

	got = lyricsFillSweepCandidates(lyricsFillRequest{manual: true, keys: map[string]bool{"b|fresh empty|": true, "c|has lyrics|": true, "zz|missing|": true}})
	want = []string{"b|fresh empty|"}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("manual keys: got %v, want %v", got, want)
	}
}

func TestLyricsFillSweepDailyCap(t *testing.T) {
	now := time.Now().Unix()
	savedCache, savedInflight := enrichCache, enrichInflight
	t.Cleanup(func() { enrichCache, enrichInflight = savedCache, savedInflight })
	enrichCache = newEnrichMap(0)
	enrichInflight = map[string]bool{}
	for i := 0; i < lyricsFillSweepDailyCap+7; i++ {
		enrichCache.set(string(rune('a'+i%26))+string(rune('a'+i/26))+"|t|", enrichEntry{TS: now - 3*24*3600})
	}
	if got := len(lyricsFillSweepCandidates(lyricsFillRequest{})); got != lyricsFillSweepDailyCap {
		t.Errorf("auto sweep should cap at %d, got %d", lyricsFillSweepDailyCap, got)
	}
	if got := len(lyricsFillSweepCandidates(lyricsFillRequest{manual: true, all: true})); got != lyricsFillSweepDailyCap+7 {
		t.Errorf("manual sweep must not cap, got %d", got)
	}
}

// 到期的比每轮上限多时,补过次数少的、上次搜得早的先搜;字典序只在两样都一样时用。手动那一轮照旧按字典序。
func TestLyricsFillSweepOrdersByAttemptsThenAge(t *testing.T) {
	now := time.Now().Unix()
	day := int64(24 * 3600)
	savedCache, savedInflight := enrichCache, enrichInflight
	t.Cleanup(func() { enrichCache, enrichInflight = savedCache, savedInflight })
	enrichInflight = map[string]bool{}
	enrichCache = enrichMapOf(map[string]enrichEntry{
		"a|tried thrice|":   {TS: now - 90*day, LyricsFillCount: 3, LyricsFillTS: now - 60*day},
		"b|tried recently|": {TS: now - 90*day, LyricsFillCount: 1, LyricsFillTS: now - 20*day},
		"c|re-resolved|":    {TS: now - 10*day, LyricsFillCount: 1, LyricsFillTS: now - 80*day},
		"x|never|":          {TS: now - 5*day},
		"y|never older|":    {TS: now - 6*day},
		"z|never|":          {TS: now - 5*day},
	})
	want := []string{"y|never older|", "x|never|", "z|never|", "b|tried recently|", "c|re-resolved|", "a|tried thrice|"}
	if got := lyricsFillSweepCandidates(lyricsFillRequest{}); !reflect.DeepEqual(got, want) {
		t.Errorf("auto: got %v, want %v", got, want)
	}
	for i := range lyricsFillSweepDailyCap {
		enrichCache.set(fmt.Sprintf("0%02d|often|", i), enrichEntry{TS: now - 90*day, LyricsFillCount: 2, LyricsFillTS: now - 60*day})
	}
	if got := lyricsFillSweepCandidates(lyricsFillRequest{}); len(got) != lyricsFillSweepDailyCap || !reflect.DeepEqual(got[:5], want[:5]) {
		t.Errorf("先排再截: %v", got)
	}
	if got := lyricsFillSweepCandidates(lyricsFillRequest{manual: true, all: true}); !sort.StringsAreSorted(got) {
		t.Errorf("手动按字典序: %v", got)
	}
}

func TestParseLyricsFillRequest(t *testing.T) {
	cases := []struct {
		in   string
		want lyricsFillRequest
	}{
		{"all\n", lyricsFillRequest{manual: true, all: true}},
		{"cancel", lyricsFillRequest{manual: true, cancel: true}},
		{"  周杰伦|晴天|叶惠美 \n\nA|B|C\n", lyricsFillRequest{manual: true, keys: map[string]bool{"周杰伦|晴天|叶惠美": true, "A|B|C": true}}},
		{"\n \n", lyricsFillRequest{manual: true}},
	}
	for _, c := range cases {
		if got := parseLyricsFillRequest(c.in); !reflect.DeepEqual(got, c.want) {
			t.Errorf("parse(%q) = %+v, want %+v", c.in, got, c.want)
		}
	}
}
