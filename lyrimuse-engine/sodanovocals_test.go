package main

import (
	"encoding/json"
	"net/http"
	"os"
	"strings"
	"testing"
)

// sodaFixtureSeo 读 testdata/soda 下裁过的真实 seo_track 应答(只留引擎读的字段,原值不改)。
func sodaFixtureSeo(t *testing.T, name string) sodaSeoTrackResponse {
	t.Helper()
	raw, err := os.ReadFile("testdata/soda/" + name)
	if err != nil {
		t.Fatal(err)
	}
	var body sodaSeoTrackResponse
	if err := json.Unmarshal(raw, &body); err != nil {
		t.Fatal(err)
	}
	return body
}

// sodaResultAsResolved:按 sodaProvider.Resolve 的写法把取词结果摊成这一路的结果。fromLocalClient = 曲目 id 来自汽水客户端。
func sodaResultAsResolved(r sodaResult, noLyrics, fromLocalClient bool) lyricSourceResult {
	return lyricSourceResult{source: "soda", lyr: r.lyrics, yrc: r.yrc, matchTitle: r.title, matchArtist: r.artist, matchAlbum: r.album,
		srcDur: r.durationSecs, trackFoundNoLyrics: noLyrics, noVocals: fromLocalClient && r.noVocals, identityFromLocalClient: fromLocalClient}
}

// 真实应答:Tears for Fears《The Working Hour》、Tame Impala《Ethereal Connection》有人声,汽水没录词、标 vocal==2。
// 汽水在放、曲目 id 来自汽水客户端时,别的源(Apple Music、酷我)的词照常当冠军,不按纯音乐处理;谁都没有词时才由汽水的说法
// 兜底标纯音乐。
func TestSodaVocal2FromClientIsFallbackOnly(t *testing.T) {
	saveRankState(t)
	playingFor(t, playerSoda)
	for _, f := range []string{"seo-working-hour.json", "seo-ethereal-connection.json"} {
		t.Run(f, func(t *testing.T) {
			r, noLyrics, broken := sodaParseSeoTrack(sodaFixtureSeo(t, f))
			if !noLyrics || broken || !r.empty() || !r.noVocals {
				t.Fatalf("这份应答该是有曲无词、vocal==2:noLyrics=%v broken=%v noVocals=%v", noLyrics, broken, r.noVocals)
			}
			soda := sodaResultAsResolved(r, noLyrics, true)
			for _, other := range []string{"applemusic", "kuwo"} {
				scored := rankForPlayerTest(map[string]lyricSourceResult{
					"soda": soda,
					other:  {source: other, lyr: playerTestLRC, matchTitle: "歌名", matchArtist: "歌手", srcDur: 25},
				})
				if playerSaysInstrumental(scored) || scoredHasInstrumentalMarker(scored) {
					t.Errorf("%s:汽水的 vocal==2 不该成纯音乐标记", other)
				}
				if got := pickLyricCandidate(scored); got == nil || got.Source != other {
					t.Errorf("%s 的词该当冠军,得到 %+v", other, got)
				}
			}
			scored := rankForPlayerTest(map[string]lyricSourceResult{"soda": soda})
			if pickLyricCandidate(scored) != nil {
				t.Fatal("只有汽水有曲无词时没有冠军")
			}
			if ok, src := instrumentalFromScored(scored, "歌手", "歌名", "", 25); !ok || src != "soda no vocals" {
				t.Errorf("谁都没有词时汽水的说法兜底标纯音乐,得到 %v %q", ok, src)
			}
			var marker *scoredLyricCandidateResult
			for i := range scored {
				if scored[i].TrackFoundNoLyrics && scored[i].Source == "soda" {
					marker = &scored[i]
				}
			}
			if marker == nil || !marker.NoVocalsFallback || marker.Title == "" || marker.SourceReportedDurationSecs <= 0 {
				t.Errorf("有曲无词那条伪候选该带兜底位和认到的曲目信息,得到 %+v", marker)
			}
		})
	}
}

// 别的源搜出来的纯音乐标记照常排在汽水的兜底前面;曲目 id 是搜出来的(不是汽水客户端给的)时汽水的 vocal==2 不算数。
func TestSodaNoVocalsFallbackOrder(t *testing.T) {
	saveRankState(t)
	playingFor(t, playerSoda)
	r, noLyrics, _ := sodaParseSeoTrack(sodaFixtureSeo(t, "seo-working-hour.json"))
	scored := rankForPlayerTest(map[string]lyricSourceResult{
		"soda": sodaResultAsResolved(r, noLyrics, true),
		"qq":   {source: "qq", noVocals: true},
	})
	if ok, src := instrumentalFromScored(scored, "歌手", "歌名", "", 25); !ok || src != "qq" {
		t.Errorf("搜出来的标记排在汽水兜底前面,得到 %v %q", ok, src)
	}
	searched := rankForPlayerTest(map[string]lyricSourceResult{"soda": sodaResultAsResolved(r, noLyrics, false)})
	if ok, src := instrumentalFromScored(searched, "歌手", "歌名", "", 25); ok {
		t.Errorf("搜出来的 id 不该给纯音乐结论,得到 %q", src)
	}
}

// 开播补问:汽水那一路说没有人声(兜底位)也算,补一轮时别的源有词就照常选词。
func TestPlayerSaysNoVocalsNowCountsSodaFallback(t *testing.T) {
	src := goFuncSource(t, "playernovocals.go", "playerSaysNoVocalsNow")
	if !containsCode(src, "return playerSaysInstrumental(scored) || slices.ContainsFunc(scored, func(c scoredLyricCandidateResult) bool { return c.NoVocalsFallback })") {
		t.Error("playerSaysNoVocalsNow 要同时认播放器标记和汽水的兜底位")
	}
}

// 真实联想 + 应答:陈奕迅《想哭》在汽水上只搜得到《Sound & Sight》里 vocal==2 的纯音乐版(214.8 秒),本地 243.4 秒。
// 标成没有人声的候选时长差超过 1% 不收:汽水这一路「没找到」,不报「有这首、没词」。
func TestSodaSearchSkipsInstrumentalVersionOfVocalSong(t *testing.T) {
	sug, err := os.ReadFile("testdata/soda/sug-xiangku-eason.json")
	if err != nil {
		t.Fatal(err)
	}
	seo := sodaFixtureSeo(t, "seo-xiangku-instrumental.json")
	id := seo.SeoTrack.Track.ID
	f := sodaSuggestFake(t, http.StatusOK, "", string(sug), map[string]sodaSeoTrackResponse{id: seo})
	r, noLyrics := sodaLyricBySearch(qqRoundCtx(), "陈奕迅", "想哭", "你的陈奕迅 国语精选", 243.414)
	if !r.empty() || noLyrics {
		t.Errorf("纯音乐版不该认成本地这首:empty=%v noLyrics=%v title=%q", r.empty(), noLyrics, r.title)
	}
	if n := f.count("https://" + sodaSeoTrackHost + sodaSeoTrackPath); n != 1 {
		t.Errorf("带歌手的那条对上了(歌名、歌手、版本),不问其余 3 条,实际 %d 次 seo_track", n)
	}
	// 本地这首就是纯音乐版时照收。
	it, ok := sodaSearchItemFromSeo(seo, id)
	if !ok || !it.NoVocals {
		t.Fatalf("seo_track 的 vocal==2 该进候选:%+v", it)
	}
	if sodaNoVocalsElsewhere(it, "想哭 (Instrumental)", "") {
		t.Error("本地是纯音乐版时不收紧时长、不往后排")
	}
	if s := sodaCandidateScore(it, "陈奕迅", "想哭", "", 0); s < 0 {
		t.Error("本地时长未知时不收紧")
	}
	if s := sodaCandidateScore(it, "陈奕迅", "想哭", "", 214.0); s < 0 {
		t.Error("时长差在 1% 以内照收(没录词的有人声歌)")
	}
}

// 标成没有人声、本地又不是纯音乐版的排在其余候选后面,同分时也一样。
func TestSodaRankPutsNoVocalsLast(t *testing.T) {
	items := []sodaSearchItem{
		{ID: "inst", Name: "想哭", Artist: "陈奕迅", Duration: 243.4, NoVocals: true},
		{ID: "vocal", Name: "想哭", Artist: "陈奕迅", Duration: 240.8},
	}
	if got := sodaRankCandidates(items, "陈奕迅", "想哭", "", 243.4); strings.Join(got, ",") != "vocal,inst" {
		t.Errorf("有人声的先试,得到 %v", got)
	}
	if got := sodaRankCandidates(items, "陈奕迅", "想哭 (伴奏)", "", 243.4); len(got) != 0 {
		t.Errorf("版本闸照旧:伴奏版本地对不带标记的候选,得到 %v", got)
	}
}

// 搜索那条路有曲无词:交回认到的那一条的歌名、歌手、专辑、时长,解析决策里看得到认的是哪一条。
func TestSodaSearchNoLyricsCarriesMatch(t *testing.T) {
	seo := sodaFixtureSeo(t, "seo-working-hour.json")
	id := seo.SeoTrack.Track.ID
	sug := `{"status_info":{},"sugs":[{"suggestion":"The Working Hour Tears For Fears","content_type":"track","entity":{"track":{"id":"` + id + `"}}}]}`
	f := sodaSuggestFake(t, http.StatusOK, "", sug, map[string]sodaSeoTrackResponse{id: seo})
	r, noLyrics := sodaLyricBySearch(qqRoundCtx(), "Tears for Fears", "The Working Hour", "Songs From The Big Chair (Super Deluxe)", 391.941)
	if !r.empty() || !noLyrics {
		t.Fatalf("该是有曲无词:empty=%v noLyrics=%v", r.empty(), noLyrics)
	}
	if r.title != "The Working Hour" || r.artist != "Tears For Fears" || r.album != "Songs From The Big Chair - Deluxe" || r.durationSecs != 391.662 {
		t.Errorf("有曲无词要带认到的曲目信息,得到 %+v", r)
	}
	if n := f.count("https://" + sodaSeoTrackHost + sodaSeoTrackPath); n != 1 {
		t.Errorf("联想时问过的那条取词时不再问,实际 %d 次", n)
	}
}

// 汽水的 noVocals 到了排序这一层,身份不算本机的(别的歌那一轮、搜出来的 id)就不带兜底位。
func TestSodaNoVocalsFallbackNeedsLocalIdentity(t *testing.T) {
	saveRankState(t)
	playingFor(t, playerSoda)
	scored := rankForPlayerTest(map[string]lyricSourceResult{"soda": {source: "soda", trackFoundNoLyrics: true, noVocals: true}})
	for _, c := range scored {
		if c.NoVocalsFallback {
			t.Fatalf("身份不是本机给的,不该带兜底位:%+v", c)
		}
	}
}
