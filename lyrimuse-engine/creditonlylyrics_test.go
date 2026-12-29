package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// 判只剩署名多认的几种排版:中文职务带空格冒号、几个职务连写、中英职务加竖线、英文职务行(有别的署名撑着时)、别的语言的
// 纯音乐占位整行。正文取自歌词库里实际被当成歌词存下的职员表。
func TestCreditOnlyLRCRecognizesCreditTables(t *testing.T) {
	cases := map[string]string{
		"中文职务带空格冒号,夹一行英文乐器名": "[00:00.00] 作曲 : A.R. Rahman/Riyasdeen Riyan\n[00:00.00] 编曲 : Samuel Willson\n[00:00.00] 制作人 : A.R.Rahman\n" +
			"[00:01.00] 音频助理 : Bharath Arjunan\n[00:02.00] 和声 : Rakshita Suresh\n[00:03.00] 吉他 : Keba Jeremiah\n[00:05.00] 鼓 : Tom Claire\n" +
			"[00:06.00] Sitar : Asad Khan\n[00:07.00] 人声 : A.R. Rahman/Asha Bhosle\n[00:11.00] 母带工程师 : Suresh Permal\n[00:14.00] 低音提琴 : Jack Tustin",
		"Scratch 和人声": "[00:00.00] 作词 : Damian Kowalski\n[00:00.00] 作曲 : Piotr Gędek/Dawid Matyjasiak\n[00:00.00] 制作人 : Soulpete\n" +
			"[00:01.00] 编程 : Soulpete\n[00:02.00] Scratch : DJ HWR\n[00:03.00] 人声 : BonSoul/Bonson",
		"中英职务加竖线": "[00:04.41]作曲 Music｜JOYCE 就以斯\n[00:05.53]製作 Producer｜楊峻綱 Kang・JOYCE 就以斯\n[00:06.60]編曲 Arranger｜JOYCE 就以斯\n" +
			"[00:07.38]木吉他 Acoustic  Guitarist｜JOYCE 就以斯\n[00:08.17]錄音工程師 Recording Engineer｜楊峻綱 Kang [Guitar]\n" +
			"[00:11.20]母帶後期處理工程師 Mastering Engineer｜Dale Becker",
		"职务连写加纯音乐占位": "[00:00.00] 作词 : 王祈然\n[00:01.00] 作曲/编曲 : 刘书阳\n[00:02.00] 吉他 : 王照明\n[00:03.00] 制作人/混音母带 : 刘嘉颖_JOJO\n" +
			"[00:04.00] 商务统筹 : 张梦露\n[00:05.00]纯音乐，请欣赏",
		"英文职务表": "[ti:Don't Say You Love Me (Instrumental)]\n[ar:Jin]\n[offset:0]\n[00:00.50]Don't Say You Love Me (Instrumental) - Jin\n" +
			"[00:01.88]Lyrics by：Nathan Fertig/Wyatt Sanders\n[00:03.06]Composed by：Nathan Fertig/Wyatt Sanders\n[00:04.24]Produced by：Tiggs/Wyatt Sanders\n" +
			"[00:05.27]Keyboard：Wyatt Sanders\n[00:06.00]Guitar：Tiggs\n[00:06.55]Bass：Wyatt Sanders\n[00:07.26]Programming：Tiggs\n" +
			"[00:08.00]Recording Engineers：Tiggs @ The Coop/Wyatt Sanders @ BAMF Sound\n[00:13.77]Mastering Engineer：Chris Gehringer @ Sterling Sound",
		"葡语占位": "[00:00.08]Apenas melodia\n[00:00.40]Apenas melodia\n[00:00.67]Apenas melodia",
		"酷我的职员表(连写职务超过八个字)": "[00:00.66]Random Piano（无序钢琴曲）\n[00:06.08]作曲：肖骏\n[00:11.43]制作人/编曲/吉他/合成器/电鼓/编辑：肖骏\n" +
			"[00:16.72]钢琴：肖骏、杨光\n[00:22.02]鼓：安雨\n[00:27.33]录音工程师：袁祥赫Dom、肖骏\n[00:32.73]鼓录音棚：Cashmere studio\n" +
			"[00:38.05]立体声/杜比全景声混音工程师：Daniel J Schlett@Sound Work International\n[00:43.44]母带工程师: Matt Colton @London Metropolis Studios\n" +
			"[00:48.92]未经许可,不得翻唱或使用",
		"英文职务表跟在纯音乐占位后面": "[00:00.00] 作曲 : Rolf Løvland\n[00:01.00] 编曲 : Rolf Løvland\n[00:02.00] 制作人 : Rolf Løvland\n" +
			"[00:05.00]纯音乐，请欣赏\n[03:29.78] Oboe/English Horn : David Agnew\n[03:30.69] Violin : Fionnuala Sherry\n[03:31.60] Guitar/Mandolin : Des Moore\n" +
			"[03:32.05] Harp : Andrea Marlish\n[03:33.41] Recording Engineer : Andrew Boland",
		"九个字的中英职务": "[00:00.00]贝贝 - 李荣浩\n[00:00.01]词：李荣浩\n[00:00.01]曲：李荣浩\n[00:00.02]制作人Producer：李荣浩\n" +
			"[00:00.29]录音室Recording Studio：北京一样音乐录音室\n[00:00.50]母带后期处理工程师Mastering Engineer：周天澈TC Z.\n" +
			"[00:00.55]母带后期处理录音室Mastering Studio：TC Faders\n[00:00.60]OP：一样音乐工作室\n[00:00.69]贝贝",
		"九个字的职务带空格冒号,跟在占位后面": "[00:00.00] 编曲 : 陶喆\n[00:01.00] 制作人 : 陶喆\n[00:05.00]纯音乐，请欣赏\n" +
			"[00:27.42] 母带后期处理录音室 : A&M Mastering Studios\n[00:28.05] 录音师 : Craig Burbidge\n" +
			"[00:31.17] 母带后期处理工程师 : Stephen Marcussen/Maggie Chen",
	}
	for name, lrc := range cases {
		if !isCreditOnlyLRC(lrc) {
			t.Errorf("%s: 应判只有署名", name)
		}
		if !lyricsAreCreditsOnly(lrc) {
			t.Errorf("%s: 重评护不护着时也应认成职员表", name)
		}
	}
	if !isInstrumentalPlaceholderLyric(cases["职务连写加纯音乐占位"]) || !isInstrumentalPlaceholderLyric(cases["葡语占位"]) {
		t.Error("职员表加占位、葡语占位都应判纯音乐占位")
	}
}

// 真歌词别被多认的排版判成只有署名:英文职务行的形状只在别的署名撑着时才算,竖线行要带英文职务,外语占位要整行相同。
func TestCreditOnlyLRCKeepsLyricsShapedLikeCredits(t *testing.T) {
	cases := map[string]string{
		"英文句子带冒号,没有别的署名": "[00:01.00]Oh : yeah\n[00:02.00]Baby : come on\n[00:03.00]Listen : to me\n[00:04.00]Now : we go",
		"两行署名加英文冒号句":     "[00:00.00] 作词 : 甲\n[00:00.50] 作曲 : 乙\n[00:01.00]Oh : yeah\n[00:02.00]Baby : come on\n[00:03.00]Listen : to me",
		"署名头加正文": "[00:00.00] 作词 : 甲\n[00:00.50] 作曲 : 乙\n[00:01.00] 编曲 : 丙\n[00:02.00] 吉他 : 丁\n[00:10.00]我走过你走过的路\n" +
			"[00:14.00]看过你看过的海\n[00:18.00]Keep it : real\n[00:22.00]最后还是一个人",
		"中文竖线句": "[00:01.00]春天｜花开了\n[00:02.00]夏天｜雨来了\n[00:03.00]秋天｜叶落了\n[00:04.00]冬天｜雪白了",
		"对唱标签带空格": "[00:01.00]男 : 我在这里等你\n[00:02.00]女 : 你在那里看我\n[00:03.00]男 : 风吹过山岗\n[00:04.00]女 : 雨落进海洋\n" +
			"[00:05.00]男 : 一起唱吧",
		"十个字以内的中文句子带冒号": "[00:01.00]我想对你说的那句话是：我爱你\n[00:02.00]风吹过山岗\n[00:03.00]雨落进海洋\n[00:04.00]一起唱吧",
		"十一个字以上的句子带冒号": "[00:01.00]我一直想问你那天晚上说的话：是真的吗\n[00:02.00]你说过的每一句都还在耳边回响：别走\n" +
			"[00:03.00]我们曾经一起走过的那条小路上：开满了花\n[00:04.00]后来你一个人站在下着雨的街口：等我",
		"对唱标签之外的长句": "[00:01.00]男：我在这里等你很久\n[00:02.00]女：你在那里看我\n[00:03.00]男：风吹过山岗\n[00:04.00]女：雨落进海洋\n" +
			"[00:05.00]男/女：一起唱吧",
		"葡语句子里出现那两个词": "[00:01.00]Eu canto apenas melodia sem fim\n[00:02.00]A noite cai\n[00:03.00]O mar canta\n[00:04.00]Volta pra mim",
	}
	for name, lrc := range cases {
		if isCreditOnlyLRC(lrc) {
			t.Errorf("%s: 是歌词,不该判只有署名", name)
		}
		if isInstrumentalPlaceholderLyric(lrc) {
			t.Errorf("%s: 不该判纯音乐占位", name)
		}
	}
	// 外语占位要整行相同:只有一句、句中带那两个词的不算占位。
	if isInstrumentalPlaceholderLyric("[00:01.00]Eu canto apenas melodia pra você") {
		t.Error("句中带「apenas melodia」不是占位")
	}
}

func TestResetCreditOnlyLyrics(t *testing.T) {
	withTempMigrationState(t)
	dir := withTempDecisionCache(t)
	withLyricsDir(t)
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	t.Setenv("LYRIMUSE_CACHE_DIR", t.TempDir())
	savedPins := lyricsPinsPath
	lyricsPinsPath = filepath.Join(dir, "pins.json")
	t.Cleanup(func() {
		lyricsPinsPath = savedPins
		lyricsPins, lyricsPinsRead = nil, false
	})
	if err := os.WriteFile(lyricsPinsPath, []byte(`{"version":1,"pins":{"a|校准过|b":1787650854}}`), 0o644); err != nil {
		t.Fatal(err)
	}
	lyricsPins, lyricsPinsRead = nil, false

	credits := "[00:00.00] 作词 : 甲\n[00:00.00] 作曲 : 乙\n[00:00.00] 制作人 : 丙\n[00:01.00] 编程 : 丙\n[00:02.00] Scratch : 丁\n[00:03.00] 人声 : 甲/乙"
	song := "[00:01.00]a\n[00:02.00]b\n[00:03.00]c"
	entry := func(lrc string) enrichEntry {
		d := &lyricsDecision{Path: lyricsDecisionPathFirstResolve, DecidedAt: 1, Winner: "netease", Applied: true}
		return enrichEntry{Lyrics: bt(lrc), LyricsSource: "netease", LyricsScore: 1, LyricsDecision: d, LyricsDecisionApplied: d,
			LyricsScoringVersion: lyricsScoringVersion, LyricsSourcesSeen: []string{"netease"}, CoverURL: "https://example.com/c.jpg"}
	}
	manual := entry(credits)
	manual.ManualLyrics = true
	chosen := entry(credits)
	chosen.LyricsSourceChoice = "netease"
	inst := entry(credits)
	inst.Instrumental = true
	entries := enrichMapOf(map[string]enrichEntry{
		"a|职员表|b": entry(credits), "a|歌词|b": entry(song), "a|锁定|b": manual, "a|选定来源|b": chosen,
		"a|纯音乐|b": inst, "a|校准过|b": entry(credits),
	})
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichDirty = true
	enrichMu.Unlock()
	saveEnrichCache()
	exportLyricsFiles()
	if len(lyricsFilesOwnedBy("a|职员表|b")) == 0 {
		t.Fatal("用例前提:导出了歌词文件")
	}

	resetCreditOnlyLyrics()

	enrichMu.Lock()
	for k, before := range entries.all() {
		e := enrichCache.at(k)
		if k == "a|职员表|b" {
			if !e.Lyrics.IsZero() || e.LyricsSource != "" || e.LyricsDecision != nil || e.LyricsScoringVersion != 0 {
				t.Errorf("%s 应清成没解析过,得到 source=%q lyrics=%v", k, e.LyricsSource, !e.Lyrics.IsZero())
			}
			if e.CoverURL != before.CoverURL {
				t.Errorf("%s 封面不该动", k)
			}
			continue
		}
		if !e.Lyrics.EqualString(before.Lyrics.String()) || e.LyricsSource != before.LyricsSource {
			t.Errorf("%s 不该动", k)
		}
	}
	enrichMu.Unlock()
	if len(lyricsFilesOwnedBy("a|职员表|b")) != 0 {
		t.Error("清掉的条目导出过的歌词文件应删掉")
	}
	if !migrationDone(migrationCreditOnlyLyrics, migrationCreditOnlyLyricsVersion) {
		t.Error("跑完应记水位")
	}
	if strings.Contains(credits, "纯音乐") {
		t.Fatal("用例前提:这份职员表不带占位,判废靠的是多认的排版")
	}
	// 接线:启动时紧跟 resetKuwoDurationMismatchLyrics,在导出歌词文件之前(要删它导出过的文件)。
	main := readTestdata(t, "main.go")
	step, prev := strings.Index(main, `startupStep("resetCreditOnlyLyrics", resetCreditOnlyLyrics)`), strings.Index(main, `startupStep("resetKuwoDurationMismatchLyrics"`)
	if step < 0 || prev < 0 || step < prev || step > strings.Index(main, `startupStep("exportLyricsFiles"`) {
		t.Error("main.go 应在 resetKuwoDurationMismatchLyrics 之后、exportLyricsFiles 之前跑 resetCreditOnlyLyrics")
	}
	// 记了水位之后不再跑。
	enrichMu.Lock()
	enrichCache.set("a|新来的|b", entry(credits))
	enrichMu.Unlock()
	resetCreditOnlyLyrics()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if enrichCache.at("a|新来的|b").LyricsSource != "netease" {
		t.Error("记了水位之后不该再清")
	}
}

// 清空后删掉的正文小文件,重新匹配选回同一份正文时要写回来:不然精简条目指着一个不存在的文件。
func TestRemoveEmptiedLyricsBodyRewritesSameBody(t *testing.T) {
	withTempIndexCache(t)
	t.Cleanup(func() { takeEnrichBodiesToRewrite() })
	const key, lrc = "a|同一份|b", "[00:01.00]one\n[00:02.00]two\n[00:03.00]three"
	set := func(e enrichEntry) {
		enrichMu.Lock()
		enrichCache.set(key, e)
		enrichDirty = true
		enrichMu.Unlock()
		saveEnrichCache()
	}
	set(enrichEntry{Lyrics: bt(lrc), LyricsSource: "kuwo", TS: 1})
	path := filepath.Join(enrichBodiesDir(), decisionSidecarName(key))
	if _, err := os.Stat(path); err != nil {
		t.Fatal("用例前提:写了正文小文件")
	}
	set(enrichEntry{TS: 1})
	removeEmptiedLyricsBody(key)
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("清空后应删掉正文小文件")
	}
	set(enrichEntry{Lyrics: bt(lrc), LyricsSource: "kuwo", TS: 2})
	if body, _ := readBodyForTest(t, key); body.Lyrics != lrc {
		t.Errorf("选回同一份正文应把小文件写回来,得到 %q", body.Lyrics)
	}
}

// 判据多认了九、十个字的职务之后水位升到 v2:只跑过 v1 的这一轮还要再扫一遍。
func TestResetCreditOnlyLyricsRerunsAfterV1(t *testing.T) {
	withTempMigrationState(t)
	withTempDecisionCache(t)
	withLyricsDir(t)
	savedPins := lyricsPinsPath
	lyricsPinsPath = filepath.Join(t.TempDir(), "pins.json")
	t.Cleanup(func() {
		lyricsPinsPath = savedPins
		lyricsPins, lyricsPinsRead = nil, false
	})
	lyricsPins, lyricsPinsRead = nil, false
	markMigrationDone(migrationCreditOnlyLyrics, 1)
	credits := "[00:00.00]贝贝 - 李荣浩\n[00:00.01]词：甲\n[00:00.01]曲：甲\n[00:00.02]制作人Producer：甲\n" +
		"[00:00.50]母带后期处理工程师Mastering Engineer：乙\n[00:00.55]母带后期处理录音室Mastering Studio：丙\n[00:00.69]贝贝"
	enrichMu.Lock()
	enrichCache.set("a|九个字|b", enrichEntry{Lyrics: bt(credits), LyricsSource: "kugou", LyricsScore: 174})
	enrichMu.Unlock()
	resetCreditOnlyLyrics()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if !enrichCache.at("a|九个字|b").Lyrics.IsZero() {
		t.Error("只跑过 v1 时这一轮应再扫一遍,清掉多认出来的职员表")
	}
}
