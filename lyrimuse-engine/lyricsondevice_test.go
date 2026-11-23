package main

import (
	"strings"
	"testing"
)

// 写 LyricsSource 的函数都同时写 LyricsOrigin:漏了的话换成别的源之后还记着上一份是本机读的,遥测把联网的算成本机。
func TestLyricsOriginWrittenWithSource(t *testing.T) {
	assertWrittenWithLyricsSource(t, "LyricsOrigin")
}

// 本机缓存的读取点置 onDevice,摊平成源结果时带上;联网那份不带。
func TestOnDeviceSetByLocalCacheReads(t *testing.T) {
	if !kugouSourceResult(kugouResult{lrc: "[00:01.00]a", onDevice: true}).onDevice || kugouSourceResult(kugouResult{lrc: "[00:01.00]a"}).onDevice {
		t.Error("kugou:本地缓存那份带 onDevice,联网那份不带")
	}
	if !kuwoSourceResult(kuwoResult{lyrics: "[00:01.00]a", onDevice: true}).onDevice || kuwoSourceResult(kuwoResult{lyrics: "[00:01.00]a"}).onDevice {
		t.Error("kuwo:本地缓存那份带 onDevice,联网那份不带")
	}
	qqRRCacheFixture(t, false, qqLocalCacheEntriesForTest(t, "97773"))
	if res, ok := qqLocalQRC(97773); !ok || !res.onDevice {
		t.Errorf("qq:本机缓存读到的逐字带 onDevice: ok=%v %+v", ok, res.onDevice)
	}
}

// 装候选:联网源按它自己交的 onDevice,本机类源一律算本机;打分结果原样带出,合并各轮候选时还原。
func TestOnDeviceCarriedThroughCandidates(t *testing.T) {
	var lrc strings.Builder
	for i := 0; i < 20; i++ {
		lrc.WriteString(formatLRCStamp((10+i*10)*1000) + "Line " + string(rune('A'+i)) + "\n")
	}
	body := lrc.String()
	raw := map[string]lyricSourceResult{
		"kugou":     {source: "kugou", lyr: body, srcDur: 220, matchTitle: "Song", matchArtist: "Artist", onDevice: true},
		"lrclib":    {source: "lrclib", lyr: body, srcDur: 220, matchTitle: "Song", matchArtist: "Artist"},
		"localfile": {source: "localfile", lyr: body, srcDur: 220, matchTitle: "Song", matchArtist: "Artist"},
	}
	want := map[string]bool{"kugou": true, "lrclib": false, "localfile": true}
	seen := map[string]bool{}
	for _, r := range rankLyricSourceResults("Artist", "Song", "", 220, raw) {
		w, ok := want[r.Source]
		if !ok || r.Instrumental || r.TrackFoundNoLyrics {
			continue
		}
		seen[r.Source] = true
		if r.OnDevice != w {
			t.Errorf("%s 的 OnDevice = %v,应为 %v", r.Source, r.OnDevice, w)
		}
		if lyricCandidateFromScored(r).onDevice != w {
			t.Errorf("%s 从打分结果还原候选时丢了 onDevice", r.Source)
		}
	}
	if len(seen) != len(want) {
		t.Fatalf("三个源都该出候选,只看到 %v", seen)
	}
}

// save_edit:App 交了 on_device 就按它;没交时来源没变、不是采纳候选的留着原值,否则记成不知道。
func TestSaveEditOnDevice(t *testing.T) {
	yes, no := true, false
	cases := []struct {
		name string
		req  enrichEditRequest
		want string
	}{
		{"手改正文,来源没变", enrichEditRequest{Lyrics: "[00:01.00]改过", Source: "kugou", MarkManual: true}, lyricsOriginLocal},
		{"手改正文,不带来源", enrichEditRequest{Lyrics: "[00:01.00]改过", MarkManual: true}, ""},
		{"采纳同一个源的另一份,没交 on_device", enrichEditRequest{Lyrics: "[00:01.00]另一份", Source: "kugou", FromManualPick: true}, ""},
		{"采纳本机那份", enrichEditRequest{Lyrics: "[00:01.00]本机", Source: "kugou", FromManualPick: true, OnDevice: &yes}, lyricsOriginLocal},
		{"采纳联网那份", enrichEditRequest{Lyrics: "[00:01.00]联网", Source: "qq", FromManualPick: true, OnDevice: &no}, lyricsOriginNet},
		{"换成别的源", enrichEditRequest{Lyrics: "[00:01.00]别的", Source: "qq"}, ""},
	}
	for _, c := range cases {
		e := enrichEntry{Lyrics: bt("[00:01.00]原来"), LyricsSource: "kugou", LyricsOrigin: lyricsOriginLocal}
		if err := applySaveEdit(&e, c.req); err != nil {
			t.Fatalf("%s: %v", c.name, err)
		}
		if e.LyricsOrigin != c.want {
			t.Errorf("%s: LyricsOrigin = %q,应为 %q", c.name, e.LyricsOrigin, c.want)
		}
	}
}

// 播放器自家那份记下时带上它从哪来;对齐了、不换用时不记。
func TestPlayerLyricsAltCarriesOnDevice(t *testing.T) {
	main := testPlayerLRC(0)
	cand := func(shiftMs int) scoredLyricCandidateResult {
		return scoredLyricCandidateResult{Source: "kugou", Lyrics: testPlayerLRC(shiftMs), Score: 1300, IdentityFromLocalClient: true, OnDevice: true}
	}
	if alt, ok := playerLyricsAltFrom(main, "", cand(2200), 42); !ok || alt.Lyrics == "" || alt.Origin != lyricsOriginLocal {
		t.Fatalf("换用本机读的那份:Origin 该是 local,得到 ok=%v %+v", ok, alt)
	}
	if alt, ok := playerLyricsAltFrom(main, "", cand(300), 42); !ok || alt.Lyrics != "" || alt.Origin != "" {
		t.Fatalf("对齐了只记比对过:不带 Origin,得到 ok=%v %+v", ok, alt)
	}
}
