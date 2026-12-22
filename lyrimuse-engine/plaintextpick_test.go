package main

import (
	"context"
	"encoding/json"
	"net/http"
	"testing"
)

const tokyoDomeAlbum = "Live At The Tokyo Dome, Japan 31 Aug '90"

func otherShow(source, title, album string, secs float64) scoredLyricCandidateResult {
	return scoredLyricCandidateResult{Source: source, Title: title, Artist: "Prince", Album: album, SourceReportedDurationSecs: secs, Score: 1,
		Lyrics:     "[00:10.00]other show one\n[00:20.00]other show two\n[00:30.00]other show three",
		ScoreTerms: []scoreTerm{{Kind: scoreTermDurationOvershoot, Points: -700}}}
}

func plainOf(source, title, album string, secs float64) scoredLyricCandidateResult {
	return scoredLyricCandidateResult{Source: source, Title: title, Artist: "Prince", Album: album, SourceReportedDurationSecs: secs, Score: -1,
		PlainTextOnly: true, Lyrics: source + " one\n" + source + " two\n" + source + " three"}
}

// Prince《Housequake (Live)》:酷我给的是另一场(156 秒)、LRCLIB 有本录音 151.52 秒的纯文本。没有本录音的那份时照旧用另一场的。
func TestAutoPlainTextPrefersOwnRecording(t *testing.T) {
	setFeatureForTest(t, func(f *featureFlags) {
		f.LyricsSources, f.LyricsSourceMode, f.PreferLocalFileLyrics = nil, lyricsModeSmart, false
	})
	q := plainTextQuery{"Prince", "Housequake (Live)", tokyoDomeAlbum, 151.562}
	low := otherShow("kuwo", "Housequake (Live)", "Let's Jam It (Live)", 156)
	carrier := otherShow("lrclib", "Housequake (live in Utrecht)", "Sign o' the Times", 96)
	carrier.ownPlain = recordingPlainText{lyrics: "own a\nown b\nown c", title: "Housequake (Live)", artist: "Prince", album: "Tokyo Dome 1990", durationSecs: 151.52}
	for _, c := range []struct {
		name   string
		scored []scoredLyricCandidateResult
		choice string
		want   string
	}{
		{"本录音的纯文本排在另一场前面", []scoredLyricCandidateResult{low, plainOf("lrclib", "Housequake (Live)", "Tokyo Dome 1990", 151.52)}, "", "lrclib one\nlrclib two\nlrclib three"},
		{"源带着的本录音那份", []scoredLyricCandidateResult{carrier}, "", "own a\nown b\nown c"},
		{"没有本录音的,照旧用另一场的", []scoredLyricCandidateResult{low}, "", "other show one\nother show two\nother show three"},
		{"纯文本也是另一场的,不压过去", []scoredLyricCandidateResult{low, plainOf("lrclib", "Housequake (Live)", "Nude Tour", 170)}, "", "other show one\nother show two\nother show three"},
		{"纯文本是录音室版的,时长凑巧一样也不算", []scoredLyricCandidateResult{low, plainOf("lrclib", "Housequake", "Sign o' the Times", 151.5)}, "", "other show one\nother show two\nother show three"},
		{"纯文本没报时长,说不清是不是本录音", []scoredLyricCandidateResult{low, plainOf("lrclib", "Housequake (Live)", "Tokyo Dome 1990", 0)}, "", "other show one\nother show two\nother show three"},
		{"选定了来源,只看它", []scoredLyricCandidateResult{low, plainOf("lrclib", "Housequake (Live)", "Tokyo Dome 1990", 151.52)}, "kuwo", "other show one\nother show two\nother show three"},
		{"只有纯文本:另一场的排最后", []scoredLyricCandidateResult{plainOf("deezer", "Housequake (Live)", "Nude Tour", 170), plainOf("qq", "Housequake (Live)", "Live in Tokyo", 151)}, "", "qq one\nqq two\nqq three"},
		{"只有纯文本:录音室版的排最后", []scoredLyricCandidateResult{plainOf("deezer", "Housequake", "Sign o' the Times", 151), plainOf("qq", "Housequake (Live)", "", 0)}, "", "qq one\nqq two\nqq three"},
		{"只有纯文本:只有另一场的也收", []scoredLyricCandidateResult{plainOf("deezer", "Housequake (Live)", "Nude Tour", 170)}, "", "deezer one\ndeezer two\ndeezer three"},
		{"只有纯文本:时长略有出入的不算另一场,先后照旧", []scoredLyricCandidateResult{plainOf("deezer", "Housequake (Live)", "Tokyo Dome 1990", 155), plainOf("qq", "Housequake (Live)", "Tokyo Dome 1990", 151.5)}, "", "deezer one\ndeezer two\ndeezer three"},
	} {
		if got, _ := autoPlainTextFallback(c.scored, c.choice, q); got != c.want {
			t.Errorf("%s:得到 %q,期望 %q", c.name, got, c.want)
		}
	}
	// 录音室歌:自报时长差出一个剪辑的排最后。
	studio := plainTextQuery{"Prince", "Automatic", "1999", 240}
	if _, source := autoPlainTextFallback([]scoredLyricCandidateResult{plainOf("deezer", "Automatic", "1999", 568), plainOf("qq", "Automatic", "1999", 240)}, "", studio); source != "qq" {
		t.Errorf("时长是另一个剪辑的该排最后,取了 %q", source)
	}
}

// LRCLIB:本录音只有纯文本、search 挑中另一场带时间轴的(《Little Red Corvette》)时,时间轴那份照旧交,本录音的纯文本带在旁边。
func TestLRCLIBKeepsOwnRecordingPlainText(t *testing.T) {
	const title, secs = "Little Red Corvette (Live)", 113.58
	own := lrclibSearchItem{TrackName: title, ArtistName: "Prince", AlbumName: "Tokyo Dome 1990", Duration: 113.533, PlainLyrics: "own a\nown b\nown c"}
	utrecht := lrclibSearchItem{TrackName: "Little Red Corvette (live in Utrecht)", ArtistName: "Prince", AlbumName: "Sign o' the Times", Duration: 96,
		SyncedLyrics: "[00:10.00]one\n[00:30.00]two\n[01:00.00]three"}
	ask := func(t *testing.T, get *lrclibSearchItem, search ...lrclibSearchItem) lrclibResult {
		withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
			if r.URL.Path == "/api/get" {
				if get == nil {
					return http.StatusNotFound, nil, "{}"
				}
				b, _ := json.Marshal(get)
				return http.StatusOK, nil, string(b)
			}
			b, _ := json.Marshal(search)
			return http.StatusOK, nil, string(b)
		})
		return lrclibLyric(context.Background(), "Prince", title, tokyoDomeAlbum, secs)
	}
	for name, r := range map[string]lrclibResult{
		"纯文本来自 get":    ask(t, &own, utrecht),
		"纯文本来自 search": ask(t, nil, utrecht, own),
	} {
		if r.plainOnly || r.durationSecs != 96 || r.ownPlain.lyrics != own.PlainLyrics || r.ownPlain.durationSecs != own.Duration || r.ownPlain.album != own.AlbumName {
			t.Errorf("%s:应交时间轴那份、带上本录音的纯文本,得到 %+v", name, r)
		}
	}
	withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
		if r.URL.Path == "/api/get" {
			return http.StatusNotFound, nil, "{}"
		}
		b, _ := json.Marshal([]lrclibSearchItem{utrecht, own})
		return http.StatusOK, nil, string(b)
	})
	if r := (lrclibProvider{}).Resolve(context.Background(), ProviderQuery{Artist: "Prince", Title: title, SourceTitle: title, Album: tokyoDomeAlbum, DurationSecs: secs}, RoundEnv{}); r.ownPlain.lyrics != own.PlainLyrics {
		t.Errorf("交给调度的结果要带上本录音的纯文本,得到 %+v", r.ownPlain)
	}
	near := utrecht
	near.Duration = 113.5
	if r := ask(t, &own, near); r.ownPlain.lyrics != "" {
		t.Errorf("时间轴那份就是本录音的,不用另带:%+v", r.ownPlain)
	}
	far := own
	far.Duration = 120
	if r := ask(t, nil, utrecht, far); r.ownPlain.lyrics != "" {
		t.Errorf("纯文本也不是本录音的,不带:%+v", r.ownPlain)
	}
	if r := ask(t, &own); !r.plainOnly || r.lyrics != own.PlainLyrics || r.ownPlain.lyrics != "" {
		t.Errorf("只有纯文本时照旧交纯文本:%+v", r)
	}
}
