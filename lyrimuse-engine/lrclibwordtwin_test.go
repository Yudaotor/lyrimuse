package main

import (
	"fmt"
	"strings"
	"testing"
)

// LRCLIB 搜索结果里挑哪条:时长最接近的那条没有逐字、别的同样吻合又带逐字的是同一份歌词时,用带逐字的。见 09 章决策 534。

var wordTwinLines = []string{"walking down the river", "holding on to morning", "every light is burning", "nothing left to follow",
	"singing in the garden", "waiting for the thunder", "carry me to heaven", "leave it all behind us", "turning into shadows", "falling like the water"}

// wordTwinItem 造一条:lines 逐行间隔 10 秒、整体晚 shiftMs;word 为真时 lyricsfile 里每行带两个词的逐字。
func wordTwinItem(dur float64, word bool, shiftMs int, lines []string) lrclibSearchItem {
	var lrc, doc strings.Builder
	doc.WriteString("version: '1.0'\nlines:\n")
	for i, l := range lines {
		ms := 5000 + i*10000 + shiftMs
		fmt.Fprintf(&lrc, "[%02d:%02d.%02d]%s\n", ms/60000, ms/1000%60, ms%1000/10, l)
		head, rest, _ := strings.Cut(l, " ")
		fmt.Fprintf(&doc, "- text: %s\n  start_ms: %d\n  end_ms: %d\n  words:\n  - text: '%s '\n    start_ms: %d\n    end_ms: %d\n  - text: %s\n    start_ms: %d\n    end_ms: %d\n",
			l, ms, ms+4000, head, ms, ms+1000, rest, ms+1000, ms+4000)
	}
	it := lrclibSearchItem{TrackName: "River", ArtistName: "Someone", Duration: dur, SyncedLyrics: lrc.String()}
	if word {
		it.HasWordSync, it.Lyricsfile = true, doc.String()
	}
	return it
}

func TestPickLRCLIBPrefersWordTimedTwin(t *testing.T) {
	other := []string{"xin chao moi nguoi", "hom nay troi dep", "chung ta cung hat", "bai hat mua xuan", "tren con duong nho", "duoi anh mat troi",
		"em oi dung khoc", "anh se tro ve", "ngay mai tuoi sang", "mai mai ben nhau"}
	plain := func(d float64) lrclibSearchItem { return wordTwinItem(d, false, 0, wordTwinLines) }
	word := func(d float64) lrclibSearchItem { return wordTwinItem(d, true, 0, wordTwinLines) }
	mismatched := wordTwinItem(200, true, 0, wordTwinLines)
	mismatched.Lyricsfile = wordTwinItem(200, true, 0, other).Lyricsfile
	live := word(200)
	live.TrackName = "River (Live)"
	for _, c := range []struct {
		name  string
		items []lrclibSearchItem
		local float64
		want  int
	}{
		{"时长最接近的没有逐字,换成同一份带逐字的", []lrclibSearchItem{plain(200), word(201.5)}, 200, 1},
		{"整体差几百毫秒算同一份", []lrclibSearchItem{plain(200), wordTwinItem(201, true, 400, wordTwinLines)}, 200, 1},
		{"几条带逐字的取时长最接近的", []lrclibSearchItem{plain(200), word(198.2), word(200.6), word(201)}, 200, 2},
		{"最接近的自己就有逐字,不换", []lrclibSearchItem{word(200.9), plain(203), word(202)}, 200, 0},
		{"带逐字的时长差过 2 秒,不换", []lrclibSearchItem{plain(200), word(202.5)}, 200, 0},
		{"最接近的那条自己就差过 2 秒,不换", []lrclibSearchItem{plain(203), word(203.5)}, 200, 0},
		{"带逐字的是另一个语言版本,不换", []lrclibSearchItem{plain(200), wordTwinItem(200.5, true, 0, other)}, 200, 0},
		{"带逐字的整体晚了 3 秒,不换", []lrclibSearchItem{plain(200), wordTwinItem(200.5, true, 3000, wordTwinLines)}, 200, 0},
		{"标着有逐字、lyricsfile 却不是同一份词,不换", []lrclibSearchItem{plain(200), mismatched}, 200, 0},
		{"带逐字的是现场版,不换", []lrclibSearchItem{plain(200), live}, 200, 0},
		{"不知道本地时长,照旧取第一条", []lrclibSearchItem{plain(200), word(200)}, 0, 0},
	} {
		got, plainOnly := pickLRCLIBSearchResultDetailed(c.items, "Someone", "River", "", c.local, false)
		if got == nil || plainOnly || got != &c.items[c.want] {
			idx := -1
			for i := range c.items {
				if got == &c.items[i] {
					idx = i
				}
			}
			t.Errorf("%s:挑了第 %d 条,想要第 %d 条", c.name, idx, c.want)
		}
	}
	// 挑出来的那条一路带到结果上。
	if r := lrclibPickResult([]lrclibSearchItem{plain(200), word(201)}, "Someone", "River", "", 200); r.yrc == "" || r.durationSecs != 201 {
		t.Errorf("结果应带逐字:yrc=%.40q dur=%v", r.yrc, r.durationSecs)
	}
}
