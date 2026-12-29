package main

import (
	"testing"
)

// 街声每首都报时长 0、Spotube 5.x 有的入口也报 0:会话曲长从已采纳歌词判决补(missingSessionDurationSecs),只认这两家、只填空缺。

func streetVoiceSong(pos float64, playing bool) snapshot {
	return snapshot{Title: "那些年", Artist: "胡夏", Bundle: streetVoiceCNBundleID, Playing: playing, Rate: 1, Position: pos}
}

func withStreetVoiceDecision(t *testing.T, s snapshot, secs float64) {
	t.Helper()
	enrichMu.Lock()
	saved := enrichCache
	enrichCache = enrichMapOf(map[string]enrichEntry{enrichKey(s.Artist, s.Title, s.Album): {LyricsDecisionApplied: &lyricsDecision{
		Winner: "lrclib", Candidates: []lyricsDecisionCandidate{{Source: "lrclib", SourceReportedDurationSecs: secs}}}}})
	enrichMu.Unlock()
	t.Cleanup(func() {
		enrichMu.Lock()
		enrichCache = saved
		enrichMu.Unlock()
	})
}

func TestStreetVoiceSessionDurationSecs(t *testing.T) {
	sv := streetVoiceSong(0, true)
	withStreetVoiceDecision(t, sv, 228.5)
	if got := missingSessionDurationSecs(true, 0, sv); got != 228.5 {
		t.Fatalf("街声、会话没有曲长:取歌词判决的歌曲时长,得到 %v", got)
	}
	if got := missingSessionDurationSecs(false, 0, sv); got != 0 {
		t.Fatalf("换歌那一拍不补,得到 %v", got)
	}
	if got := missingSessionDurationSecs(true, 200, sv); got != 0 {
		t.Fatalf("会话已有曲长不覆盖,得到 %v", got)
	}
	reported := sv
	reported.Duration = 199
	if got := missingSessionDurationSecs(true, 0, reported); got != 0 {
		t.Fatalf("播放器自己报了时长不补,得到 %v", got)
	}
	other := sv
	other.Bundle = "com.apple.Music"
	if got := missingSessionDurationSecs(true, 0, other); got != 0 {
		t.Fatalf("别家播放器不补,得到 %v", got)
	}
	spotube := sv
	spotube.Bundle = spotubeBundleID
	if got := missingSessionDurationSecs(true, 0, spotube); got != 228.5 {
		t.Fatalf("Spotube 5.x 从专辑页点播不报时长:同样取歌词判决的,得到 %v", got)
	}
	spotube.Duration = 199
	if got := missingSessionDurationSecs(true, 0, spotube); got != 0 {
		t.Fatalf("Spotube 报了时长不补,得到 %v", got)
	}
	noDecision := sv
	noDecision.Title = "还没解析的歌"
	if got := missingSessionDurationSecs(true, 0, noDecision); got != 0 {
		t.Fatalf("判决没出来是 0,得到 %v", got)
	}
}

// 接线:判决比会话起点晚到也补得上,补上之后打卡阈值按曲长一半算、放到一半就算一次收听。
func TestHandleBackfillsStreetVoiceSessionDuration(t *testing.T) {
	at := handleClock()
	sv := streetVoiceSong(0, true)
	p := handleTestPoller(t, sv)
	handleTick(p, at(0), sv)
	if p.sess == nil || p.sess.meta.Duration != 0 {
		t.Fatalf("判决没出来:会话曲长是 0: %+v", p.sess)
	}
	withStreetVoiceDecision(t, sv, 200)
	// 有了曲长,补全会按曲长去 Apple 目录配专辑(街声不报专辑):标成在查,不联网。
	hintKey := appleAlbumHintKey(sv.Artist, sv.Title, 200)
	appleAlbumHintMu.Lock()
	appleAlbumHintInflight[hintKey] = true
	appleAlbumHintMu.Unlock()
	t.Cleanup(func() {
		appleAlbumHintMu.Lock()
		delete(appleAlbumHintInflight, hintKey)
		appleAlbumHintMu.Unlock()
	})
	handleTick(p, at(5), streetVoiceSong(5, true))
	if p.sess.meta.Duration != 200 {
		t.Fatalf("判决到了:会话曲长补成 200,得到 %v", p.sess.meta.Duration)
	}
	if got := listenThreshold(p.sess.meta.Duration); got != 100 {
		t.Fatalf("阈值按曲长一半算,得到 %v", got)
	}
	for sec := 10; sec <= 90; sec += 10 {
		handleTick(p, at(sec), streetVoiceSong(float64(sec), true))
	}
	if p.sess.submitting || p.sess.listenSent {
		t.Fatalf("不到一半不提交: played=%v", p.sess.playedSecs)
	}
	handleTick(p, at(100), streetVoiceSong(100, true))
	if !p.sess.submitting && !p.sess.listenSent {
		t.Fatalf("放过一半该提交一次收听: played=%v", p.sess.playedSecs)
	}
}
