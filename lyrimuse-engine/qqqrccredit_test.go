package main

import (
	"net/http"
	"strings"
	"testing"
)

const (
	qqTestHeaderOnlyQRC = "[ti:Some Song]\n[ar:Someone]\n[al:Album]\n[by:]\n[offset:0]"
	qqTestCreditOnlyQRC = "[0,1000]作词：某人(0,1000)\n[1000,1000]作曲：某人(1000,1000)\n[2000,1000]编曲：某人(2000,1000)"
	// 两行真词、没有署名:很短的歌,照旧算有逐字。
	qqTestTwoLineQRC = "[1000,900]第(1000,300)一(1300,300)句(1600,300)\n[2000,900]第(2000,300)二(2300,300)句(2600,300)"
)

// 只有头部标签、或只有署名的 QRC 不填逐字和整行;只有两行真词的照旧填逐字。
func TestQQApplyQRCSkipsHeaderOnlyAndCreditOnly(t *testing.T) {
	for _, c := range []struct {
		name    string
		content string
		wantYRC bool
	}{
		{"只有头部标签", qqTestHeaderOnlyQRC, false},
		{"只有署名", qqTestCreditOnlyQRC, false},
		{"两行真词", qqTestTwoLineQRC, true},
		{"正常歌词", qqTestQRCContent, true},
	} {
		res := qqApplyQRC(qqQRCResult{}, c.content)
		if (res.yrc != "") != c.wantYRC {
			t.Errorf("%s:yrc=%q", c.name, res.yrc)
		}
		if !c.wantYRC && res.line != "" {
			t.Errorf("%s:整行也不该填:%q", c.name, res.line)
		}
	}
}

// 整行接口说没词、逐字接口给的是只有头部标签 / 只有署名的 QRC:报「有曲无词」。
func TestQQResolveHeaderOnlyQRCReportsNoLyrics(t *testing.T) {
	for _, content := range []string{qqTestHeaderOnlyQRC, qqTestCreditOnlyQRC} {
		cipher := qqEncryptQRCForTest(t, qqTestQRCXML(content))
		r := qqResolveWithLineAndQRC(t, `{"retcode":-1901,"code":-1901,"subcode":-1901}`, `{"lyric":"`+cipher+`","qrc_t":1,"lrc_t":0,"trans":"","roma":""}`)
		if r.yrc != "" || r.lyr != "" || !r.trackFoundNoLyrics {
			t.Fatalf("%q 该报有曲无词:%+v", content[:10], r)
		}
	}
}

// 整行接口给的是带时间戳、只有署名的一份:照旧交出去(打分层判 rejectCreditOnly),同时报「有曲无词」。
func TestQQResolveTimedCreditOnlyLineReportsNoLyrics(t *testing.T) {
	credits := "[00:00.00]作词：某人\n[00:01.00]作曲：某人\n[00:02.00]编曲：某人\n[00:03.00]制作人：某人"
	r := qqResolveWithLineAndQRC(t, `{"retcode":0,"code":0,"lyric":"`+strings.ReplaceAll(credits, "\n", `\n`)+`"}`, `{"lyric":"","qrc_t":0,"lrc_t":0,"trans":"","roma":""}`)
	if r.lyr != credits || !r.trackFoundNoLyrics {
		t.Fatalf("该交出署名、报有曲无词:%+v", r)
	}
	// 只有两行真词的纯文本算有词。
	if qqTrackFoundNoLyrics(true, "第一句\n第二句", "") {
		t.Error("两行真词的纯文本不该报有曲无词")
	}
	if !qqTrackFoundNoLyrics(true, "", "") || qqTrackFoundNoLyrics(true, "", "[1000,900](1000,300,0)第") {
		t.Error("空的报;有逐字不报")
	}
}

// qqResolveWithLineAndQRC:身份已缓存(mid m1),整行接口回 line、网关逐字回 qrc,跑一次 qqProvider.Resolve。
func qqResolveWithLineAndQRC(t *testing.T, line, qrc string) SourceResult {
	t.Helper()
	resetQQParityState(t)
	qqURLMu.Lock()
	qqURLCache.put("周杰伦|测试曲|叶惠美|269", qqMusicMatch{url: qqSongURL("m1"), title: "测试曲", artist: "周杰伦", album: "叶惠美", interval: 269})
	qqURLMu.Unlock()
	withQQFake(t, func(target string) (int, string) {
		switch {
		case strings.HasSuffix(target, "/lyric/fcgi-bin/fcg_query_lyric_new.fcg"):
			return http.StatusOK, line
		case strings.HasSuffix(target, "/v8/fcg-bin/fcg_play_single_song.fcg"):
			return http.StatusOK, `{"code":0,"data":[` + qqDetailRow + `]}`
		case strings.HasSuffix(target, "musicu:GetSession"):
			return http.StatusOK, musicuOK(`{"session":{"uid":"1","sid":"s1","userip":"1.1.1.1"}}`)
		case strings.HasSuffix(target, "musicu:GetPlayLyricInfo"):
			return http.StatusOK, musicuOK(qrc)
		}
		return http.StatusNotFound, ""
	})
	return qqProvider{}.Resolve(qqRoundCtx(), ProviderQuery{Artist: "周杰伦", Title: "测试曲", SourceTitle: "测试曲", Album: "叶惠美", DurationSecs: 269}, RoundEnv{})
}

// 本机缓存里是一份只有头部标签的 QRC:不算命中,照旧联网。
func TestQQLocalQRCHeaderOnlyIsNotAHit(t *testing.T) {
	cipher := qqEncryptQRCForTest(t, qqTestQRCXML(qqTestHeaderOnlyQRC))
	qqRRCacheFixture(t, false, map[string][]byte{"97773.qrc": qqArchiveStringForTest(t, cipher)})
	if res, ok := qqLocalQRC(97773); ok {
		t.Fatalf("只有头部标签不该算命中:%+v", res)
	}
}
