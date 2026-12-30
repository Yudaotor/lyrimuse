package main

import (
	"context"
	"errors"
	"os"
	"testing"
)

func withMissingRomaFixture(t *testing.T, entries enrichMap, gen func(lyrics, songLanguage, kana string) (string, error)) {
	t.Helper()
	withTempLeanCache(t)
	savedGen := missingRomaGenerator
	missingRomaBarrenMu.Lock()
	savedBarren := missingRomaBarren
	missingRomaBarren = map[string]uint64{}
	missingRomaBarrenMu.Unlock()
	t.Cleanup(func() {
		missingRomaGenerator = savedGen
		missingRomaBarrenMu.Lock()
		missingRomaBarren = savedBarren
		missingRomaBarrenMu.Unlock()
	})
	enrichMu.Lock()
	for k, e := range entries.all() {
		enrichCache.set(k, e)
	}
	enrichMu.Unlock()
	missingRomaGenerator = gen
}

// 该有读音的空条目补上(韩文、粤语、台语);纯英文不问;已有读音、手改过、标了纯音乐的不动。
func TestBackfillMissingRomaFillsOnlyEligible(t *testing.T) {
	const korean, cantonese, hokkien, english, hasRoma, manual, instrumental = "A|ko|X", "A|yue|X", "A|nan|X", "A|en|X", "A|roma|X", "A|manual|X", "A|inst|X"
	asked := map[string]string{}
	withMissingRomaFixture(t, enrichMapOf(map[string]enrichEntry{
		korean:       {Lyrics: bt("[00:01.00]사랑해요"), LyricsKana: "[kana:1あ]"},
		cantonese:    {Lyrics: bt("[00:01.00]我愛你"), SongLanguage: songLanguageCantonese},
		hokkien:      {Lyrics: bt("[00:01.00]阮愛你"), SongLanguage: songLanguageHokkien},
		english:      {Lyrics: bt("[00:01.00]hello world")},
		hasRoma:      {Lyrics: bt("[00:01.00]君の名は"), LyricsRoma: bt("[00:01.00]kimi no na wa")},
		manual:       {Lyrics: bt("[00:01.00]我爱你"), ManualLyrics: true},
		instrumental: {Lyrics: bt("[00:01.00]我爱你"), Instrumental: true},
	}), func(lyrics, lang, kana string) (string, error) {
		asked[lyrics] = lang + "|" + kana
		return "[00:01.00]roma", nil
	})
	if n := backfillMissingRoma(context.Background()); n != 3 {
		t.Fatalf("应补 3 条(韩文、粤语、台语),实补 %d", n)
	}
	if len(asked) != 3 || asked["[00:01.00]사랑해요"] != "|[kana:1あ]" || asked["[00:01.00]我愛你"] != songLanguageCantonese+"|" || asked["[00:01.00]阮愛你"] != songLanguageHokkien+"|" {
		t.Errorf("只该问韩文、粤语、台语三条,带上语种和借来的假名,实问 %v", asked)
	}
	for _, k := range []string{korean, cantonese, hokkien} {
		if got := enrichCache.at(k).LyricsRoma; !got.EqualString("[00:01.00]roma") {
			t.Errorf("%s 应补上读音,实得 %q", k, got)
		}
	}
	if got := enrichCache.at(hasRoma).LyricsRoma; !got.EqualString("[00:01.00]kimi no na wa") {
		t.Errorf("已有读音不动,实得 %q", got)
	}
	for _, k := range []string{english, manual, instrumental} {
		if !enrichCache.at(k).LyricsRoma.IsZero() {
			t.Errorf("%s 不该补读音", k)
		}
	}
}

// 判过没出读音的,正文没变就不再问;正文变了再问。helper 出错的不记,下一遍照问。
func TestBackfillMissingRomaRemembersBarrenNotErrors(t *testing.T) {
	const barren, failing = "A|barren|X", "A|failing|X"
	asked := map[string]int{}
	withMissingRomaFixture(t, enrichMapOf(map[string]enrichEntry{
		barren:  {Lyrics: bt("[00:01.00]我爱你")},
		failing: {Lyrics: bt("[00:01.00]君の名は")},
	}), func(lyrics, _, _ string) (string, error) {
		asked[lyrics]++
		if lyrics == "[00:01.00]君の名は" {
			return "", errors.New("helper timed out")
		}
		return "", nil
	})
	backfillMissingRoma(context.Background())
	backfillMissingRoma(context.Background())
	if asked["[00:01.00]我爱你"] != 1 {
		t.Errorf("没出读音的第二遍不该再问,实问 %d 次", asked["[00:01.00]我爱你"])
	}
	if asked["[00:01.00]君の名は"] != 2 {
		t.Errorf("helper 出错的下一遍要再问,实问 %d 次", asked["[00:01.00]君の名は"])
	}
	enrichMu.Lock()
	e := enrichCache.at(barren)
	e.Lyrics = bt("[00:01.00]我爱你们")
	enrichCache.set(barren, e)
	enrichMu.Unlock()
	backfillMissingRoma(context.Background())
	if asked["[00:01.00]我爱你们"] != 1 {
		t.Errorf("正文变了要再问,实问 %d 次", asked["[00:01.00]我爱你们"])
	}
}

// 起 helper 期间正文被换掉的,算出来的读音不写回。
func TestBackfillMissingRomaSkipsChangedLyrics(t *testing.T) {
	const key = "A|changed|X"
	withMissingRomaFixture(t, enrichMapOf(map[string]enrichEntry{key: {Lyrics: bt("[00:01.00]我爱你")}}), func(string, string, string) (string, error) {
		enrichMu.Lock()
		e := enrichCache.at(key)
		e.Lyrics = bt("[00:01.00]你好")
		enrichCache.set(key, e)
		enrichMu.Unlock()
		return "[00:01.00]wǒ ài nǐ", nil
	})
	if n := backfillMissingRoma(context.Background()); n != 0 || !enrichCache.at(key).LyricsRoma.IsZero() {
		t.Errorf("正文中途换了不该写回,实补 %d、读音 %q", n, enrichCache.at(key).LyricsRoma)
	}
}

func TestMissingRomaBackfillWiring(t *testing.T) {
	src, err := os.ReadFile("main.go")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(src), "startMissingRomaBackfill(ctx)") {
		t.Error("main.go 没接 startMissingRomaBackfill")
	}
}

// 判过「没什么可注音的」只记摘要:正文、语种、借来的假名有一样不同就要认得出,字段之间不能串。
func TestBarrenRomaPrintTellsEveryPartApart(t *testing.T) {
	base := barrenRoma{lyrics: bt("[00:01.00]a"), songLanguage: "ja", kana: "かな"}
	if base.print() != (barrenRoma{lyrics: bt("[00:01.00]a"), songLanguage: "ja", kana: "かな"}).print() {
		t.Fatal("内容一样的摘要要一样")
	}
	seen := map[uint64]string{base.print(): "原样"}
	for name, m := range map[string]barrenRoma{
		"正文不同":  {lyrics: bt("[00:01.00]b"), songLanguage: "ja", kana: "かな"},
		"没有正文":  {songLanguage: "ja", kana: "かな"},
		"语种不同":  {lyrics: base.lyrics, songLanguage: "ko", kana: "かな"},
		"假名不同":  {lyrics: base.lyrics, songLanguage: "ja", kana: "カナ"},
		"字段串了位": {lyrics: base.lyrics, songLanguage: "jaか", kana: "な"},
	} {
		if was, dup := seen[m.print()]; dup {
			t.Errorf("%s 跟 %s 的摘要一样", name, was)
		}
		seen[m.print()] = name
	}
}
