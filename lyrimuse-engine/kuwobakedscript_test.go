package main

import (
	"strings"
	"testing"
)

// 酷我烘入译文的真实正文(缓存里裁出来的):泰文 GUNNER《แอ๊ดคาราบาว》、西里尔 Noize MC《Светлая полоса》。原文一句、下一行中文译文挂在
// 下一句的时间戳上,跟拉丁字母的歌同一个形状。
func kwThaiBaked(t *testing.T) string { return readTestdata(t, "testdata/kuwo/gunner-baked-thai.lrc") }
func kwCyrillicBaked(t *testing.T) string {
	return readTestdata(t, "testdata/kuwo/noize-baked-cyrillic.lrc")
}

func TestWidenKuwoForeignLine(t *testing.T) {
	for _, c := range []struct {
		text string
		want bakedLineClass
	}{
		{"เขาคือพี่แอ๊ดคาราบาว", bakedLineForeign},
		{"В пепельной пустыне полярная ночь", bakedLineForeign},
		{"صبوری کن و دور بشو از غم", bakedLineForeign},
		{"Ελλάδα", bakedLineForeign},
		{"Ок", bakedLineForeign},
		{"ก", bakedLineMixed},
		{"Lyrics by：Visaroot Chantajhon", bakedLineSkip},
		{"…… 1 2", bakedLineMixed},
		{"ภาษา 中文", bakedLineHan},
		{"我的爱", bakedLineHan},
		{"I never knew", bakedLineForeign},
	} {
		bl := classifyBakedLine("[00:01.00]" + c.text)
		widenKuwoForeignLine(&bl)
		if bl.class != c.want {
			t.Errorf("%q:类别 %v,期望 %v", c.text, bl.class, c.want)
		}
	}
}

// 泰文、西里尔文的歌:逐行认这条路把中文译文摘出来、挂回原文那句的时间戳;整首判断那条不放宽。
func TestKuwoSharedStampNonLatinScripts(t *testing.T) {
	for _, c := range []struct {
		name, body string
		wantTr     []string
		keep       []string
	}{
		{"泰文", kwThaiBaked(t),
			[]string{"[00:16.46]他就是卡拉宝的 Aed 哥", "[00:20.45]泰国的超级英雄", "[00:32.10]Aed 哥，你太硬核了"},
			[]string{"[00:16.46]เขาคือพี่แอ๊ดคาราบาว", "[00:01.35]Lyrics by：Visaroot Chantajhon"}},
		{"西里尔", kwCyrillicBaked(t),
			[]string{"[00:11.17]极夜笼罩灰烬荒漠", "[00:18.87]像被五层黑色胶带", "[00:31.38]他们说右脚步幅更长"},
			[]string{"[00:11.17]В пепельной пустыне полярная ночь", "[00:02.57]Noize MC -“亮条纹”"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			if _, _, _, n := splitBakedTranslation(c.body, "", true); n != 0 {
				t.Fatalf("用例前提 / 整首判断不放宽:摘了 %d 行", n)
			}
			clean, tr, n := adoptKuwoBakedTranslation(c.body, true)
			if n < 10 {
				t.Fatalf("应逐行摘出译文,只摘了 %d 行", n)
			}
			trLines, cleanLines := splitLyricLines(tr), splitLyricLines(clean)
			for _, w := range c.wantTr {
				if !containsLine(trLines, w) {
					t.Errorf("译文里应有 %q", w)
				}
			}
			for _, w := range c.keep {
				if !containsLine(cleanLines, w) {
					t.Errorf("正文里应留着 %q", w)
				}
			}
			for _, l := range cleanLines {
				if bl := classifyBakedLine(l); bl.class == bakedLineHan && strings.Contains(tr, bl.text) {
					t.Errorf("摘走的译文还留在正文里: %q", l)
				}
			}
			if len(trLines)+len(cleanLines) != len(splitLyricLines(c.body)) {
				t.Errorf("正文 %d 行 + 译文 %d 行应等于原文 %d 行", len(cleanLines), len(trLines), len(splitLyricLines(c.body)))
			}
		})
	}
}

// 译文那一行夹着别的文字的字母时,跟拉丁字母一样数:泰文夹两个汉字的不是译文。
func TestSharedStampTranslationTextCountsAllLetters(t *testing.T) {
	const thai = "เขาคือพี่แอ๊ดคาราบาว"
	for _, c := range []struct {
		text string
		want bool
	}{
		{"他就是卡拉宝的哥哥", true},
		{"ภาษา 中文", false},
		{"Светлая 光明之路", false},
		{"光明之路光明之路 Ок", true},
		{"日本語のうた", false},
	} {
		if got := sharedStampTranslationText(c.text, thai); got != c.want {
			t.Errorf("%q:%v,期望 %v", c.text, got, c.want)
		}
	}
}

func containsLine(lines []string, want string) bool {
	for _, l := range lines {
		if l == want {
			return true
		}
	}
	return false
}

// 存量:水位 v2 重扫,泰文歌的译文摘到译文轨(目标语言中文),读音清掉;同一条再跑不变;手动锁定的不动。
func TestMigrateKuwoSharedStampTranslationNonLatin(t *testing.T) {
	withTempMigrationState(t)
	withTempDecisionCache(t)
	saved := features()
	t.Cleanup(func() { setFeatures(saved) })
	featuresRef().LyricsTranslationLanguage = "zh"
	markMigrationDone(migrationKuwoSharedStampTranslation, 1)
	thai := kwThaiBaked(t)
	enrichMu.Lock()
	enrichPath = ""
	enrichCache.set("GUNNER|แอ๊ดคาราบาว (feat. YOUNGGU)|x", enrichEntry{LyricsSource: "kuwo", Lyrics: bt(thai), LyricsRoma: bt("[00:16.46]khao khue")})
	enrichCache.set("a|locked|b", enrichEntry{LyricsSource: "kuwo", Lyrics: bt(thai), ManualLyrics: true})
	enrichMu.Unlock()
	if migrationKuwoSharedStampTranslationVersion < 2 {
		t.Fatal("判据改了,水位要升到 v2,已经跑过 v1 的存量才会重扫")
	}
	migrateKuwoSharedStampTranslation()
	enrichMu.Lock()
	e, locked := enrichCache.at("GUNNER|แอ๊ดคาราบาว (feat. YOUNGGU)|x"), enrichCache.at("a|locked|b")
	enrichMu.Unlock()
	wantClean, wantTr, _ := adoptKuwoBakedTranslation(thai, true)
	if !e.Lyrics.EqualString(wantClean) || !e.LyricsTr.EqualString(wantTr) || e.LyricsTrLang != "zh" || e.LyricsTrSource != "" {
		t.Fatalf("应摘到译文轨: tr=%q lang=%q src=%q", firstLine(e.LyricsTr.String()), e.LyricsTrLang, e.LyricsTrSource)
	}
	if !e.LyricsRoma.IsZero() {
		t.Error("读音按旧正文生成的,应清掉")
	}
	if !locked.Lyrics.EqualString(thai) {
		t.Error("手动锁定的不动")
	}
	if !migrationDone(migrationKuwoSharedStampTranslation, migrationKuwoSharedStampTranslationVersion) {
		t.Error("跑完应记上 v2 水位")
	}
}
