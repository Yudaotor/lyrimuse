package main

import (
	"slices"
	"strconv"
	"testing"
)

// 建表的写法不留解析决策,要用时从快照那一条现取:取到的跟条目上的一样;证据看的是同步留底时,照留底那份。
func TestSongVariantDecisionsComeFromSnapshot(t *testing.T) {
	saved := songSharePreOf
	t.Cleanup(func() { songSharePreOf = saved })
	pre := enrichEntry{Lyrics: bt("[00:01.00]pre"), LyricsDecision: &lyricsDecision{Path: "pre-latest"}, LyricsDecisionApplied: &lyricsDecision{Path: "pre-applied"}}
	songSharePreOf = func(key string, _ enrichEntry) (enrichEntry, bool) { return pre, key == "a|copy|x" }
	own := enrichEntry{Lyrics: bt("[00:01.00]own"), LyricsDecision: &lyricsDecision{Path: "latest"}, LyricsDecisionApplied: &lyricsDecision{Path: "applied"}}
	copied := own
	copied.LyricsEntityOrigin = "a|own|x"
	src := &songEntitySource{cache: enrichMapOf(map[string]enrichEntry{"a|copy|x": copied, "a|own|x": own})}
	for i, want := range [][2]string{{"pre-latest", "pre-applied"}, {"latest", "applied"}} {
		v := src.variants(src.cache.sortedKeys())[i]
		if v.applied != nil {
			t.Errorf("%s:写法里不该留着解析决策", v.key)
		}
		if d := v.appliedDecision(); d == nil || d.Path != "applied" {
			t.Errorf("%s:采用的那份 %+v", v.key, d)
		}
		latest, applied := v.evidenceDecisions()
		if latest == nil || applied == nil || latest.Path != want[0] || applied.Path != want[1] {
			t.Errorf("%s:证据看的两槽 %+v %+v", v.key, latest, applied)
		}
	}
}

// 规划完只留要重搜的那几组:下标换成新的、各自的歌词跟着走,其余写法和证据边放掉。
func TestSongEntityKeepGroups(t *testing.T) {
	b := &songEntityBuild{partial: true, decisionsDir: "d", clusters: [][]int{{0, 1, 2, 3, 4}}, shareOf: []int{0, 1, 1, 3, 1}, edges: make([]songEdge, 3)}
	own := make([]*songPlanLyrics, 5)
	for i := range own {
		b.variants = append(b.variants, songVariant{key: strconv.Itoa(i), artist: "a" + strconv.Itoa(i), title: "t", album: "l", durationSecs: float64(i),
			lyrics: bt("词" + strconv.Itoa(i)), albums: map[string]string{"x": "1"}})
		own[i] = &songPlanLyrics{fp: strconv.Itoa(i)}
	}
	groups, kept := b.keepGroups([][]int{{4, 1}, {3}}, own)
	var got []string
	for _, ms := range groups {
		for _, m := range ms {
			v := &b.variants[m]
			got = append(got, v.key+kept[m].fp)
			if v.artist != "a"+v.key || v.title != "t" || v.album != "l" || strconv.Itoa(int(v.durationSecs)) != v.key || !v.lyrics.Equal(bt("词"+v.key)) {
				t.Errorf("重搜要用的字段丢了: %+v", v)
			}
			if v.albums != nil {
				t.Errorf("重搜用不着的不该留着: %+v", v.albums)
			}
		}
		got = append(got, "/")
	}
	if want := []string{"44", "11", "/", "33", "/"}; !slices.Equal(got, want) {
		t.Errorf("得到 %v", got)
	}
	if len(b.variants) != 3 || b.clusters != nil || b.edges != nil || !b.partial || b.decisionsDir != "d" {
		t.Errorf("该只剩要重搜的写法: %+v", b)
	}
}
