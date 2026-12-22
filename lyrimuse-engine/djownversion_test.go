package main

import "testing"

func TestDJOwnVersionNaming(t *testing.T) {
	type side struct {
		artist, title, album string
		secs                 float64
	}
	for _, c := range []struct {
		name        string
		local, cand side
		want        bool
	}{
		{"DJ 自己的歌,候选多写(DJ版)", side{"DJ阿君", "误闯天家", "", 196}, side{"DJ阿君", "误闯天家 (DJ版)", "误闯天家（DJ版）", 196}, true},
		{"合作署名,版名写着这位 DJ、夹零宽字符", side{"邓寓君(等什么君)、DJKrix痕", "关山酒", "", 146}, side{"邓寓君(等什么君)、DJKrix\u200b痕", "关山酒 (DJ Krix\u200b痕版)", "关山酒 DJ Krix\u200b痕版", 146}, true},
		{"时长差正好 1%", side{"DJ阿君", "误闯天家", "", 200}, side{"DJ阿君", "误闯天家 (DJ版)", "", 198}, true},
		{"时长差超过 1%", side{"DJ阿君", "误闯天家", "", 200}, side{"DJ阿君", "误闯天家 (DJ版)", "", 197.9}, false},
		{"不知道候选时长", side{"DJ阿君", "误闯天家", "", 196}, side{"DJ阿君", "误闯天家 (DJ版)", "", 0}, false},
		{"不知道本地时长", side{"DJ阿君", "误闯天家", "", 0}, side{"DJ阿君", "误闯天家 (DJ版)", "", 196}, false},
		{"歌手不是 DJ,候选是 DJ 版", side{"周杰伦", "稻香", "魔杰座", 223}, side{"周杰伦", "稻香 (DJ阿若版)", "魔杰座", 223}, false},
		{"歌手不是 DJ,候选署名里有 DJ", side{"周杰伦", "稻香", "", 223}, side{"周杰伦、DJ阿若", "稻香 (DJ阿若版)", "", 223}, false},
		{"候选署名不是这位 DJ", side{"DJ阿君", "误闯天家", "", 196}, side{"承桓", "误闯天家 (DJ版)", "", 196}, false},
		{"版名写着另一位 DJ", side{"DJ阿君", "误闯天家", "", 196}, side{"DJ阿君", "误闯天家 (DJ小鱼儿版)", "", 196}, false},
		{"反过来:本地写了 DJ 版、候选没写", side{"DJ阿君", "误闯天家 (DJ版)", "", 196}, side{"DJ阿君", "误闯天家", "", 196}, false},
		{"还多一个 Live", side{"DJ阿君", "误闯天家", "", 196}, side{"DJ阿君", "误闯天家 (DJ版) (Live)", "", 196}, false},
		{"还多一个伴奏", side{"DJ阿君", "误闯天家", "", 196}, side{"DJ阿君", "误闯天家 (DJ版伴奏)", "", 196}, false},
		{"两边都是 Live,只多 DJ 版", side{"DJ阿君", "误闯天家 (Live)", "", 196}, side{"DJ阿君", "误闯天家 (Live) (DJ版)", "", 196}, true},
		{"候选没有 DJ 版名", side{"DJ阿君", "误闯天家", "", 196}, side{"DJ阿君", "误闯天家", "", 196}, false},
		{"名字以 Dj 开头的不是 DJ", side{"Django", "Song", "", 196}, side{"Django", "Song (DJ版)", "", 196}, false},
	} {
		got := djOwnVersionNaming(c.local.artist, c.local.title, c.local.album, c.local.secs, c.cand.artist, c.cand.title, c.cand.album, c.cand.secs)
		if got != c.want {
			t.Errorf("%s: %v,期望 %v", c.name, got, c.want)
		}
		// 检索层跟打分层同一条:限定词对不上时,拦不拦正好跟它相反。
		if versionTagsMismatch(c.local.title, c.local.album, c.cand.title, c.cand.album) {
			if rej := versionTagsRejected(c.local.artist, c.local.title, c.local.album, c.local.secs, c.cand.artist, c.cand.title, c.cand.album, c.cand.secs); rej == c.want {
				t.Errorf("%s: 检索层拦=%v,跟豁免 %v 对不上", c.name, rej, c.want)
			}
		}
	}
}

func TestDJCreditNames(t *testing.T) {
	for artist, want := range map[string]string{
		"DJ阿君": "阿君", "邓寓君(等什么君)、DJKrix痕": "krix痕", "DJ Snake": "snake", "Dj 阿智": "阿智", "dj阿智": "阿智",
		"ＤＪ阿智": "阿智", "Django": "", "Djo": "", "周杰伦": "", "DJ": "", "": "",
	} {
		got := ""
		if n := djCreditNames(artist); len(n) > 0 {
			got = n[0]
		}
		if got != want {
			t.Errorf("djCreditNames(%q) = %q,期望 %q", artist, got, want)
		}
	}
	if n := djCreditNames("DJ布总/DJ铁柱"); len(n) != 2 {
		t.Errorf("两位 DJ 应都认出:%v", n)
	}
}

// 打分:DJ 自己的歌不扣 600,歌词头 [ti:] 写着同一个版名也不扣;歌手不是 DJ、时长差超过 1% 照扣。
func TestScoreDJOwnVersion(t *testing.T) {
	const body = "[ti:误闯天家 (DJ版)]\n[00:10.00]我闯了天家误了终身\n[00:60.00]不敢沾染佛前茶\n[01:40.00]只作凡人赴雪月风花\n[03:00.00]绕过胭脂楼打散结发扣"
	penalty := func(artist, candArtist string, candSecs float64, lyrics string) int {
		c := lyricCandidate{source: "kugou", lyrics: lyrics, title: "误闯天家 (DJ版)", artist: candArtist, sourceReportedDurationSecs: candSecs}
		_, terms := scoreLyricCandidateDetailed(artist, "误闯天家", "", 196, c, false, 0)
		return scoreTermPoints(terms, scoreTermVersionTags)
	}
	if p := penalty("DJ阿君", "DJ阿君", 196, body); p != 0 {
		t.Errorf("DJ 自己的歌只多一个版名,不该扣,扣了 %d", p)
	}
	if p := penalty("承桓", "承桓", 196, body); p != -versionMismatchPenalty {
		t.Errorf("歌手不是 DJ,候选是 DJ 版,照扣 %d,得到 %d", -versionMismatchPenalty, p)
	}
	if p := penalty("DJ阿君", "DJ阿君", 193, body); p != -versionMismatchPenalty {
		t.Errorf("时长差 1.5%% 照扣,得到 %d", p)
	}
	if p := penalty("DJ阿君", "DJ阿君", 196, "[ti:误闯天家 (Live)]"+body[len("[ti:误闯天家 (DJ版)]"):]); p != -versionMismatchPenalty {
		t.Errorf("歌词头写着另一个版本照扣,得到 %d", p)
	}
}
