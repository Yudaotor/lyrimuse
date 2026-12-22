package main

import (
	"net/http"
	"slices"
	"strings"
	"testing"
)

func TestApplemusicBareTitle(t *testing.T) {
	for _, c := range []struct{ title, want string }{
		{"1999 (2019 Remaster)", "1999"},
		{"People Make The World Go 'Round (Album Version)", "People Make The World Go 'Round"},
		{"Bad - 2012 Remaster", "Bad"},
		{"圣诞星 (feat. 杨瑞代)", "圣诞星"},
		// 括号和结尾说明都有的一次去干净,不分两种写法各搜一次。
		{"Song (feat. X) - 2012 Remaster", "Song"},
		{"Song (feat. X) [2012 Remaster]", "Song"},
		// 没有括号的、整个歌名都在括号里的没有别的写法。
		{"尘埃", ""},
		{"(尘埃)", ""},
		// 开头的「Medley:」不是括号,不去。
		{"Medley: Greatdayndamornin' / Booty", ""},
		// 另一次录音:去掉括号搜回来的是别的录音。
		{"Bambi (Live)", ""},
		{"California Gurls (Armand Van Helden Remix)", ""},
		{"Devil's Pie (Radio Edit)", ""},
		{"少年 (伴奏)", ""},
		{"Song - Live at Y", ""},
		// 明说第几个的、「(with 某某)」在拼搜索词时已经去掉,再搜就是同一个词。
		{"You Rock My World (Part 2)", ""},
		{"Hold My Hand (with Akon)", ""},
	} {
		if got := applemusicBareTitle(c.title); got != c.want {
			t.Errorf("applemusicBareTitle(%q) = %q,期望 %q", c.title, got, c.want)
		}
	}
}

// amBareSearch:按搜索词回结果的假服务器;searches 是问过的「区|语言|搜索词」。
func amBareSearch(t *testing.T, answers map[string]string) *[]string {
	t.Helper()
	withApplemusicCreds(t, "cn")
	searches := &[]string{}
	withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
		switch {
		case r.URL.Path == "/v1/storefronts/cn":
			return http.StatusOK, nil, `{"data":[{"attributes":{"defaultLanguageTag":"zh-Hans-CN","supportedLanguageTags":["zh-Hans-CN","en-GB"]}}]}`
		case strings.HasSuffix(r.URL.Path, "/search"):
			sf := strings.Split(strings.TrimPrefix(r.URL.Path, "/v1/catalog/"), "/")[0]
			key := sf + "|" + r.URL.Query().Get("l") + "|" + r.URL.Query().Get("term")
			*searches = append(*searches, key)
			if body, ok := answers[key]; ok {
				return http.StatusOK, nil, body
			}
			return http.StatusOK, nil, `{"results":{},"meta":{"results":{"order":[],"rawOrder":[]}}}`
		case strings.HasSuffix(r.URL.Path, "/syllable-lyrics"):
			return http.StatusOK, nil, amTestLyricsBody(amTestLineTTML)
		}
		return http.StatusNotFound, nil, ""
	})
	return searches
}

// 真实形状:「PRINCE 1999 (2019 Remaster)」在 cn 区搜回 0 条,「PRINCE 1999」第一条就是本地这一录音。
func TestApplemusicRetriesWithoutBracket(t *testing.T) {
	searches := amBareSearch(t, map[string]string{"cn||PRINCE 1999": amTestSearchBody(
		amTestSong("214145248", "1999", "PRINCE", "1999", 379266, true),
		amTestSong("1479565278", "1999 (2019 Remaster)", "PRINCE", "1999 (Super Deluxe Edition)", 373747, true))})
	r := resolveApplemusicLyric(qqRoundCtx(), "PRINCE", "1999 (2019 Remaster)", "1999 (Super Deluxe Edition)", 373, "", "")
	if r.empty() || r.songID != "1479565278" {
		t.Fatalf("应当按去掉括号的歌名搜到本地这一录音: id=%q", r.songID)
	}
	if want := []string{"cn||PRINCE 1999 (2019 Remaster)", "cn||PRINCE 1999"}; !slices.Equal(*searches, want) {
		t.Errorf("搜索次序 = %q,期望 %q(搜到就停,不再换语言、换区)", *searches, want)
	}
}

func TestApplemusicBareRetryLimits(t *testing.T) {
	const full = "cn||PRINCE 1999 (2019 Remaster)"
	hit := amTestSearchBody(amTestSong("1", "1999 (2019 Remaster)", "PRINCE", "1999 (Super Deluxe Edition)", 373747, true))
	noLyrics := amTestSong("2", "1999 (2019 Remaster)", "PRINCE", "1999 (Super Deluxe Edition)", 373747, true)
	noLyrics.Attributes.HasLyrics = false
	for _, c := range []struct {
		name, title string
		answers     map[string]string
		want        []string
		wantID      string
	}{
		{"原样搜得到就不再搜", "1999 (2019 Remaster)", map[string]string{full: hit}, []string{full}, "1"},
		{"原样认出同一录音但没词,不再搜", "1999 (2019 Remaster)", map[string]string{full: amTestSearchBody(noLyrics)}, []string{full}, ""},
		{"去掉括号认出同一录音但没词,不再换区", "1999 (2019 Remaster)", map[string]string{"cn||PRINCE 1999": amTestSearchBody(noLyrics)},
			[]string{full, "cn||PRINCE 1999"}, ""},
		// 比的是本地原样歌名:去掉括号搜回来的现场版不收,接着照旧换语言、换区。
		{"去掉括号只搜回现场版,照旧往下搜", "1999 (2019 Remaster)",
			map[string]string{"cn||PRINCE 1999": amTestSearchBody(amTestSong("3", "1999 (Live)", "PRINCE", "Live", 390000, true))},
			[]string{full, "cn||PRINCE 1999", "cn|en-GB|PRINCE 1999 (2019 Remaster)", "jp||PRINCE 1999 (2019 Remaster)"}, ""},
		// 两种说明都有,整轮也只多搜一次。
		{"括号和结尾说明都有,只多搜一次", "1999 (feat. X) - 2019 Remaster", nil,
			[]string{"cn||PRINCE 1999 (feat. X) - 2019 Remaster", "cn||PRINCE 1999", "cn|en-GB|PRINCE 1999 (feat. X) - 2019 Remaster",
				"jp||PRINCE 1999 (feat. X) - 2019 Remaster"}, ""},
		// 本地写着不删减,去掉括号搜回来的删减版不收:闸看的是本地原样歌名。
		{"去掉括号只搜回删减版,不收", "1999 (Explicit)",
			map[string]string{"cn||PRINCE 1999": amTestSearchBody(amTestSong("4", "1999 (Clean)", "PRINCE", "Other", 390000, true))},
			[]string{"cn||PRINCE 1999 (Explicit)", "cn||PRINCE 1999", "cn|en-GB|PRINCE 1999 (Explicit)", "jp||PRINCE 1999 (Explicit)"}, ""},
		{"另一次录音不去括号", "1999 (Live)", nil,
			[]string{"cn||PRINCE 1999 (Live)", "cn|en-GB|PRINCE 1999 (Live)", "jp||PRINCE 1999 (Live)"}, ""},
	} {
		t.Run(c.name, func(t *testing.T) {
			applemusicEnglishTagMu.Lock()
			saved := applemusicEnglishTags
			applemusicEnglishTags = map[string]string{"cn": "en-GB"}
			applemusicEnglishTagMu.Unlock()
			t.Cleanup(func() {
				applemusicEnglishTagMu.Lock()
				applemusicEnglishTags = saved
				applemusicEnglishTagMu.Unlock()
			})
			searches := amBareSearch(t, c.answers)
			r := resolveApplemusicLyric(qqRoundCtx(), "PRINCE", c.title, "1999 (Super Deluxe Edition)", 373, "", "")
			if !slices.Equal(*searches, c.want) {
				t.Errorf("搜索次序 = %q,期望 %q", *searches, c.want)
			}
			if r.songID != c.wantID {
				t.Errorf("挑中 %q,期望 %q", r.songID, c.wantID)
			}
		})
	}
}

// 去掉括号那一次没问成:照旧往下搜,这一轮的查无结论不缓存。
func TestApplemusicBareRetryFailureIsIncomplete(t *testing.T) {
	withApplemusicCreds(t, "cn")
	withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
		if strings.HasSuffix(r.URL.Path, "/search") && r.URL.Query().Get("term") == "方大同 爱爱爱" {
			return http.StatusBadRequest, nil, ""
		}
		return http.StatusOK, nil, `{"results":{},"meta":{}}`
	})
	ctx, sub := withLyricSubFetch(qqRoundCtx())
	if got := applemusicNameCandidates(ctx, "cn", "方大同", "爱爱爱 (2019 Remaster)", "爱爱爱", 200, "test-dev-token", nil); got != nil || sub.complete(ctx) {
		t.Fatalf("去括号那次搜索 400: 候选 %v,complete=%v,期望 没有 / false", got, sub.complete(ctx))
	}
}
