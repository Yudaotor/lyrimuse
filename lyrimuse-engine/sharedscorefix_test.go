package main

import (
	"fmt"
	"strings"
	"testing"
)

// longTimedLRC:n 行、每行一个不同时间戳的逐行歌词,每行正文约 40 字节。
func longTimedLRC(n int) string {
	var b strings.Builder
	for i := range n {
		fmt.Fprintf(&b, "[%02d:%02d.%02d]这是第%d句很长的歌词正文内容\n", i/60, i%60, i%100, i)
	}
	return b.String()
}

// 超过两万字节的逐行歌词照样算带时间戳:各源取词、打分、译文 / 罗马音能不能用都走 isTimedLRC。
func TestIsTimedLRCAcceptsLongLyrics(t *testing.T) {
	for _, n := range []int{600, 3000} {
		lrc := longTimedLRC(n)
		if len(lrc) < 20000 {
			t.Fatalf("测试数据只有 %d 字节,没过两万", len(lrc))
		}
		if !isTimedLRC(lrc) {
			t.Errorf("%d 行 / %d 字节的逐行歌词应当算带时间戳", n, len(lrc))
		}
	}
	// 长度不放行没有时间戳的长文本:判据仍是行数和比例。
	plain := "[00:01.00]作词:某某\n" + strings.Repeat("一行没有时间戳的纯文本歌词\n", 1000)
	if len(plain) < 20000 || isTimedLRC(plain) {
		t.Errorf("只有一行带时间戳的长文本(%d 字节)不该算带时间戳", len(plain))
	}
	if !neteaseLyricsUsable(longTimedLRC(600), false) {
		t.Error("网易云兄弟条目取回的长歌词应当能用")
	}
}

// 打分层不把长歌词判成 rejectNotTimed。
func TestScoreLyricCandidateKeepsLongTimedLyrics(t *testing.T) {
	lrc := longTimedLRC(600)
	c := lyricCandidate{source: "netease", lyrics: lrc}
	score, terms := scoreLyricCandidateDetailed("某歌手", "很长的歌", "", 600, c, false, 0)
	if score < 0 {
		t.Fatalf("长歌词被判废:%d %+v", score, terms)
	}
	for _, term := range terms {
		if term.Kind == scoreRejectNotTimed {
			t.Fatalf("长歌词不该出现 %s", scoreRejectNotTimed)
		}
	}
}

// 「 - Single」「 - EP」不参与专辑比对:只靠它撑起来的包含和词元都不算,去掉后才对上的不升档。
func TestAlbumScoreIgnoresSingleOrEPSuffix(t *testing.T) {
	cases := []struct {
		cand, local string
		want        int
	}{
		// 只共享发行形式那个词:不算。
		{"和の国 - Single", "Wano - Single", 0},
		{"Manuscritos, Capítulo I - EP", "Nosso Amor Envelheceu - EP", 0},
		{"我要你看穿我不是杀了我 - Single", "Hello - Single", 0},
		// 只有一边带后缀时,它的「single」也不跟另一边名字里的 single 相认。
		{"Halo - Single", "Single Ladies", 0},
		{"Single Ladies", "Halo - Single", 0},
		// 候选专辑就叫「Single」「EP」:归一后被本地专辑名的后缀包含,不算包含。
		{"Single", "Hayaty Msh Tamam - Single", 0},
		{"EP", "Lilac - EP", 0},
		// 别的共享词照数,只是不数 single / ep。
		{"This & That (This Remixes) - EP", "This & That (That Remixes) - EP", 3},
		// 逐字相等照旧 200(含两边都带同一个后缀)。
		{"Lilac - Single", "Lilac - Single", 200},
		{"Lilac", "Lilac", 200},
		// 一边带后缀、一边不带:仍在包含档,不升到 200(Apple 结果里同名单曲和专辑靠这一档分先后)。
		{"Lilac", "Lilac - Single", 100},
		{"Lilac - Single", "Lilac", 100},
		// 两边后缀不同:去掉后缀才相等,留在词元档。
		{"Lilac - EP", "Lilac - Single", 1},
		// 去掉后缀才包含的同样留在词元档。
		{"Love Story (Taylor's Version)", "Love Story - Single", 2},
		// 名字里本来就有的 single / ep 照常比(不是结尾那个后缀)。
		{"Single Ladies (Put a Ring on It)", "Single Ladies - Single", 2},
		{"EP Collection", "The EP Collection", 100},
	}
	for _, c := range cases {
		if got := albumScore(c.cand, c.local); got != c.want {
			t.Errorf("albumScore(%q, %q) = %d, want %d", c.cand, c.local, got, c.want)
		}
	}
}

// 打分层的专辑亲和跟着变:只共享「single」的候选不再拿 +40,同名单曲照旧 +75。
func TestIdentityTermPointsIgnoresSingleOrEPSuffix(t *testing.T) {
	album := func(candAlbum string) int {
		a, _ := identityTermPoints("Velvet", "Velvet - Single", lyricCandidate{album: candAlbum, title: "Velvet"})
		return a
	}
	if got := album("ベルベットの詩 - Single"); got != 0 {
		t.Errorf("只共享 single 的专辑亲和 = %d, want 0", got)
	}
	if got := album("Velvet"); got != 75 {
		t.Errorf("同名单曲的专辑亲和 = %d, want 75", got)
	}
	if got := album("Velvet - Single"); got != 150 {
		t.Errorf("逐字相等的专辑亲和 = %d, want 150", got)
	}
}
