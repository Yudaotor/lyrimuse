package main

import (
	"strings"
	"testing"
)

// 孤证让位(描述符的 YieldsToPeerNoLyrics,只有 VIBE 带):别家明说纯音乐或没有歌词、它又没有互证时判废。见 09 章决策 481。

// peerNoLyricsTestLRC:20 行,时间轴整体挪 shiftMs(时间轴一模一样的两份算同一份副本,不算互证)。
func peerNoLyricsTestLRC(prefix string, shiftMs int) string {
	var b strings.Builder
	for i := 0; i < 20; i++ {
		b.WriteString(formatLRCStamp((10+i*10)*1000+shiftMs) + prefix + " line " + string(rune('A'+i)) + " goes on and on\n")
	}
	return b.String()
}

func peerNoLyricsVibe() lyricSourceResult {
	return lyricSourceResult{lyr: peerNoLyricsTestLRC("Dada", 0), matchTitle: "Song", matchArtist: "Artist", srcDur: 220}
}

// peerNoLyricsVerdict:排完序那条 VIBE 候选的分数和第一项。
func peerNoLyricsVerdict(t *testing.T, scored []scoredLyricCandidateResult, source string) (int, string) {
	t.Helper()
	for _, c := range scored {
		if c.Source == source && !c.Instrumental && !c.TrackFoundNoLyrics {
			kind := ""
			if len(c.ScoreTerms) > 0 {
				kind = c.ScoreTerms[0].Kind
			}
			return c.Score, kind
		}
	}
	t.Fatalf("没有 %s 候选: %+v", source, scored)
	return 0, ""
}

func TestPeerNoLyricsYieldRankRound(t *testing.T) {
	const artist, title, album, dur = "Artist", "Song", "", 220.0
	qqInstrumental := lyricSourceResult{instrumental: true, matchTitle: "Song", matchArtist: "Artist"}
	qqNoLyrics := lyricSourceResult{trackFoundNoLyrics: true, matchTitle: "Song", matchArtist: "Artist"}
	sodaNoVocals := lyricSourceResult{trackFoundNoLyrics: true, noVocals: true, identityFromLocalClient: true, matchTitle: "Song", matchArtist: "Artist"}
	sodaNoLyrics := lyricSourceResult{trackFoundNoLyrics: true, matchTitle: "Song", matchArtist: "Artist"}
	peer := lyricSourceResult{lyr: peerNoLyricsTestLRC("Dada", 300), matchTitle: "Song", matchArtist: "Artist", srcDur: 220}
	for _, c := range []struct {
		name     string
		raw      map[string]lyricSourceResult
		rejected bool
	}{
		{"别家说纯音乐、没有互证", map[string]lyricSourceResult{"vibe": peerNoLyricsVibe(), "qq": qqInstrumental}, true},
		{"别家说有歌没词、没有互证", map[string]lyricSourceResult{"vibe": peerNoLyricsVibe(), "qq": qqNoLyrics}, true},
		{"汽水有歌没词(不是没人声兜底)", map[string]lyricSourceResult{"vibe": peerNoLyricsVibe(), "soda": sodaNoLyrics}, true},
		{"只有汽水「没人声」兜底", map[string]lyricSourceResult{"vibe": peerNoLyricsVibe(), "soda": sodaNoVocals}, false},
		{"别家说纯音乐、但有一家正文互证", map[string]lyricSourceResult{"vibe": peerNoLyricsVibe(), "qq": qqInstrumental, "lrclib": peer}, false},
		{"没人说纯音乐或没词", map[string]lyricSourceResult{"vibe": peerNoLyricsVibe()}, false},
	} {
		scored := rankLyricSourceResults(artist, title, album, dur, c.raw)
		score, kind := peerNoLyricsVerdict(t, scored, "vibe")
		if got := score == -1 && kind == scoreRejectPeersSayNoLyrics; got != c.rejected {
			t.Errorf("%s:判废=%v,期望 %v(%d %q)", c.name, got, c.rejected, score, kind)
		}
		if c.rejected {
			if best := pickLyricCandidate(scored); best != nil && best.Source == "vibe" {
				t.Errorf("%s:判废的候选不能当选", c.name)
			}
		}
	}

	// 不带这个开关的源照旧:同样孤证、别家说纯音乐,LRCLIB 那份不动。
	scored := rankLyricSourceResults(artist, title, album, dur, map[string]lyricSourceResult{"lrclib": peerNoLyricsVibe(), "qq": qqInstrumental})
	if score, kind := peerNoLyricsVerdict(t, scored, "lrclib"); score < 0 || kind == scoreRejectPeersSayNoLyrics {
		t.Errorf("不带开关的源不动: %d %q", score, kind)
	}
}

// 多轮合并:VIBE 在原串轮、说纯音乐的在变体轮,合并后照样判废;变体轮也没人说时不动。
func TestPeerNoLyricsYieldMergedRounds(t *testing.T) {
	const artist, title, album, dur = "Artist", "Song", "", 220.0
	base := rankLyricSourceResults(artist, title, album, dur, map[string]lyricSourceResult{"vibe": peerNoLyricsVibe()})
	if score, _ := peerNoLyricsVerdict(t, base, "vibe"); score < 0 {
		t.Fatalf("前提:原串轮里 VIBE 那份能用 %d", score)
	}
	extra := rankLyricSourceResults(artist, title, album, dur, map[string]lyricSourceResult{
		"qq": {instrumental: true, matchTitle: "Song", matchArtist: "Artist"}})
	merged := mergeLyricCandidateRounds(artist, title, album, dur, base, extra)
	if score, kind := peerNoLyricsVerdict(t, merged, "vibe"); score != -1 || kind != scoreRejectPeersSayNoLyrics {
		t.Errorf("合并后别家说纯音乐:判废,实际 %d %q", score, kind)
	}
	merged = mergeLyricCandidateRounds(artist, title, album, dur, base, nil)
	if score, _ := peerNoLyricsVerdict(t, merged, "vibe"); score < 0 {
		t.Errorf("没人说纯音乐:不动,实际 %d", score)
	}
}

// 只有 VIBE 带这个开关;没登记的名字不带。
func TestProviderRegistryYieldsToPeerNoLyrics(t *testing.T) {
	got := registryNameSet(func(d *ProviderDescriptor) bool { return d.YieldsToPeerNoLyrics })
	if len(got) != 1 || !got[lyricSourceVibe] {
		t.Errorf("只有 vibe 带 YieldsToPeerNoLyrics: %v", sortedKeys(got))
	}
	if !lyricProviders().sourceYieldsToPeerNoLyrics(lyricSourceVibe) || lyricProviders().sourceYieldsToPeerNoLyrics("nope") {
		t.Error("生产代码读到的跟描述符一致")
	}
}
