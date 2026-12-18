package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"
)

// 只有符号的专辑名:normLoose 后是空串,不能走包含 / 词元档。
func TestAlbumScoreSymbolOnly(t *testing.T) {
	for _, c := range []struct {
		candidate, target string
		want              int
	}{
		{"?", `68'29"`, 0},
		{`68'29"`, "?", 0},
		{"?", "?", 200},
		{"÷", "÷ (Deluxe)", 100},
		{"÷ (Deluxe)", "÷", 100},
		{"÷ - Single", "÷", 100},
		{"?", "÷", 0},
		{"...", "?", 0},
		{"★", "", 0},
		{"", "★", 0},
		{" ? ", "?", 200},
		{"Divide", "÷", 0},
		{"? - Single", "! - Single", 0},
		{"÷ (Deluxe)", "× (Deluxe)", 0},
		{"? - Single", "?", 100},
		{"(Untitled)", "(Untitled)", 200},
		{" ", "  ", 0},
		{"？", "?", 200},
		{"？ (Deluxe)", "?", 100},
		{" ", "★", 0},
	} {
		if got := albumScore(c.candidate, c.target); got != c.want {
			t.Errorf("albumScore(%q, %q) = %d, want %d", c.candidate, c.target, got, c.want)
		}
	}
	if got := appleStorefrontAlbumScore("?", `68'29"`); got != 0 {
		t.Errorf("appleStorefrontAlbumScore(?, 68'29\") = %d, want 0", got)
	}
	if got := appleStorefrontAlbumScore("? - Single", "! - Single"); got != 0 {
		t.Errorf("两张只有符号的单曲不同名: %d, want 0", got)
	}
	if got := albumScore("68'29\"", "68'29\""); got != 200 {
		t.Errorf("正常专辑名照旧: %d", got)
	}
}

// 只有符号的专辑名、歌名拼进缓存键时不跟别的撞在一起。
func TestLooseKeyPartSymbolOnly(t *testing.T) {
	keys := map[string]string{}
	for _, album := range []string{"", "?", "÷", "...", "★", "68'29\""} {
		k := appleStorefrontAlbumKey("陈奕迅", album)
		if prev, ok := keys[k]; ok {
			t.Errorf("专辑 %q 和 %q 撞成同一个键 %q", album, prev, k)
		}
		keys[k] = album
	}
	if appleStorefrontAlbumKey("陈奕迅", "?") != appleStorefrontAlbumKey("陳奕迅", " ? ") {
		t.Error("同一张符号专辑的键该跟繁简、空白无关")
	}
	if looseKeyPart("68'29\"") != normLoose("68'29\"") || looseKeyPart("   ") != "" {
		t.Error("normLoose 不为空时就用它;只有空白是空串")
	}
	if titleCacheKeyPart("?") == titleCacheKeyPart("!") || titleCacheKeyPart("?") == "" {
		t.Error("只有符号的歌名该各自成键")
	}
	if titleCacheKeyPart("F**k") != "fk" || titleCacheKeyPart("****") != "****" {
		t.Errorf("打了码的照旧: %q %q", titleCacheKeyPart("F**k"), titleCacheKeyPart("****"))
	}
	for _, pair := range [][2]string{{"? - Single", "! - Single"}, {"÷ (Deluxe)", "× (Deluxe)"}, {"? (Live)", "! (Live)"}} {
		if looseKeyPart(pair[0]) == looseKeyPart(pair[1]) {
			t.Errorf("%q 和 %q 撞键", pair[0], pair[1])
		}
	}
	if looseKeyPart("(Untitled)") != "untitled" || looseKeyPart("Hello (Live)") != normLoose("Hello (Live)") {
		t.Error("主体不是只有符号的照旧用 normLoose")
	}
}

// 歌名只有符号时汽水联想一条不挑。
func TestSodaSuggestCandidatesSymbolTitle(t *testing.T) {
	sugs := []sodaSuggestion{{ID: "1", Text: "随便 什么 歌"}, {ID: "2", Text: "陈奕迅 ?"}}
	if w, r := sodaSuggestCandidates(sugs, "陈奕迅", "?", nil, 5); len(w)+len(r) != 0 {
		t.Errorf("歌名只有符号该一条不挑: %v %v", w, r)
	}
	if w, _ := sodaSuggestCandidates(sugs, "陈奕迅", "歌", nil, 5); len(w) != 0 {
		t.Errorf("对照:有字的歌名照常挑: %v", w)
	}
}

func TestAppleStorefrontTranslatedTitle(t *testing.T) {
	for _, c := range []struct {
		local, storefront string
		want              bool
	}{
		{"灰色轨迹", "The Thief", true},
		{"唯一", "Only One", true},
		{"Lilac", "ライラック", false},
		{"一坪半", "4.95m² Dream", true},
		{"Airport In 10:30 (Live)", "Airport In 10:30 (Live)", false},
		{"一场误会", "一場誤會", false},
		{"Shall We Dance (现场版)", "Shall We Dance (Live)", false},
	} {
		if got := appleStorefrontTranslatedTitle(c.local, c.storefront); got != c.want {
			t.Errorf("appleStorefrontTranslatedTitle(%q, %q) = %v, want %v", c.local, c.storefront, got, c.want)
		}
	}
	for _, c := range []struct {
		local, credit string
		want          bool
	}{
		{"Beyond", "Cody Carpenter", false},
		{"G.E.M. 邓紫棋", "G.E.M.", true},
		{"邓紫棋", "G.E.M.", true},
		{"陈奕迅", "Eason Chan", true},
		{"卢广仲", "Crowd Lu", true},
		{"李玖哲", "王力宏", false},
	} {
		if got := appleStorefrontTranslatedCreditOK(c.local, c.credit); got != c.want {
			t.Errorf("appleStorefrontTranslatedCreditOK(%q, %q) = %v, want %v", c.local, c.credit, got, c.want)
		}
	}
}

// 区服遍历:只有符号的店面专辑不会被当成本地专辑;本地中文、店面英文且署名是同一种文字的另一个名字时,曲名、署名都不收。
func TestAppleStorefrontTraversalSymbolAlbumAndTranslatedTitle(t *testing.T) {
	t.Run("店面专辑「?」不当成《68'29\"》", func(t *testing.T) {
		withStorefrontAlbums(t, map[string]storefrontAlbumFake{
			"US": {"?", "Eason Chan", []itunesResult{
				{TrackName: "Baby Song", ArtistName: "Eason Chan", TrackTimeMillis: 198500},
				{TrackName: "Life Goes On", ArtistName: "Eason Chan", TrackTimeMillis: 240000}}},
		}, nil)
		names, title, _ := appleStorefrontIdentitiesAndTitle(context.Background(), "陈奕迅", "我们不哭了", `68'29"`, 195.667, nil)
		if title != "" || len(names) != 0 {
			t.Errorf("曲名 %q 署名 %v,期望都空", title, names)
		}
	})
	t.Run("对照:本地专辑也是「?」照常定位", func(t *testing.T) {
		withStorefrontAlbums(t, map[string]storefrontAlbumFake{
			"US": {"?", "Eason Chan", []itunesResult{
				{TrackName: "Baby Song", ArtistName: "Eason Chan", TrackTimeMillis: 198500},
				{TrackName: "Life Goes On", ArtistName: "Eason Chan", TrackTimeMillis: 240000}}},
		}, nil)
		names, _, _ := appleStorefrontIdentitiesAndTitle(context.Background(), "陈奕迅", "Baby Song", "?", 198.5, nil)
		if !slices.Contains(names, "Eason Chan") {
			t.Errorf("署名 %v,期望收 Eason Chan", names)
		}
	})
	t.Run("别人同名专辑里的英文曲名:曲名、署名都不收", func(t *testing.T) {
		withStorefrontAlbums(t, map[string]storefrontAlbumFake{
			"US": {"Control", "Cody Carpenter", []itunesResult{
				{TrackName: "The Thief", ArtistName: "Cody Carpenter", TrackTimeMillis: 241000},
				{TrackName: "Interlude", ArtistName: "Cody Carpenter", TrackTimeMillis: 95000}}},
		}, nil)
		names, title, _ := appleStorefrontIdentitiesAndTitle(context.Background(), "Beyond", "灰色轨迹", "Control", 240, nil)
		if title != "" || slices.Contains(names, "Cody Carpenter") {
			t.Errorf("曲名 %q 署名 %v,期望都不收", title, names)
		}
	})
	t.Run("对照:自己的英文译名照用", func(t *testing.T) {
		withStorefrontAlbums(t, map[string]storefrontAlbumFake{
			"US": {"T.I.M.E. - EP", "G.E.M.", []itunesResult{
				{TrackName: "Only One", ArtistName: "G.E.M.", TrackTimeMillis: 253700},
				{TrackName: "Time", ArtistName: "G.E.M.", TrackTimeMillis: 220000}}},
		}, nil)
		if _, title, _ := appleStorefrontIdentitiesAndTitle(context.Background(), "G.E.M. 邓紫棋", "唯一", "Time", 253, nil); title != "Only One" {
			t.Errorf("曲名 %q,期望 Only One", title)
		}
	})
	t.Run("旧结论被挡:缓存里那位署名去掉", func(t *testing.T) {
		withStorefrontAlbums(t, map[string]storefrontAlbumFake{
			"US": {"Control", "Cody Carpenter", []itunesResult{
				{TrackName: "The Thief", ArtistName: "Cody Carpenter", TrackTimeMillis: 241000},
				{TrackName: "Interlude", ArtistName: "Cody Carpenter", TrackTimeMillis: 95000}}},
		}, nil)
		key := appleStorefrontAlbumKey("Beyond", "Control")
		disk := filepath.Join(t.TempDir(), "artist.json")
		data, _ := json.Marshal(appleStorefrontArtistFile{Version: appleStorefrontArtistCacheVersion, Entries: map[string][]string{key: {"Cody Carpenter"}}})
		if os.WriteFile(disk, data, 0o644) != nil {
			t.Fatal("写测试文件失败")
		}
		appleStorefrontArtistMu.Lock()
		savedPath := appleStorefrontArtistPath
		appleStorefrontArtistPath = disk
		appleStorefrontArtistMu.Unlock()
		t.Cleanup(func() {
			appleStorefrontArtistMu.Lock()
			appleStorefrontArtistPath = savedPath
			appleStorefrontArtistMu.Unlock()
		})
		withStorefrontLegacy(t, "Beyond", "Control", "灰色轨迹", "The Thief", []string{"Cody Carpenter"})
		names, title, _ := appleStorefrontIdentitiesAndTitle(context.Background(), "Beyond", "灰色轨迹", "Control", 240, nil)
		if title != "" || len(names) != 0 {
			t.Errorf("曲名 %q 署名 %v,期望都空", title, names)
		}
		appleStorefrontArtistMu.Lock()
		cached, ok := appleStorefrontArtistCache[key]
		appleStorefrontArtistMu.Unlock()
		if !ok || len(cached) != 0 {
			t.Errorf("署名缓存该改成空: %v %v", cached, ok)
		}
		var f appleStorefrontArtistFile
		raw, _ := os.ReadFile(disk)
		if json.Unmarshal(raw, &f) != nil || len(f.Entries[key]) != 0 {
			t.Errorf("盘上那条该去掉: %s", raw)
		}
	})
	t.Run("只有旧署名、没有旧曲名:被挡的那位同样去掉", func(t *testing.T) {
		withStorefrontAlbums(t, map[string]storefrontAlbumFake{
			"US": {"Control", "Cody Carpenter", []itunesResult{
				{TrackName: "The Thief", ArtistName: "Cody Carpenter", TrackTimeMillis: 241000},
				{TrackName: "Interlude", ArtistName: "Cody Carpenter", TrackTimeMillis: 95000}}},
		}, nil)
		key := appleStorefrontAlbumKey("Beyond", "Control")
		disk := filepath.Join(t.TempDir(), "artist.json")
		data, _ := json.Marshal(appleStorefrontArtistFile{Version: appleStorefrontArtistCacheVersion, Entries: map[string][]string{key: {"Cody Carpenter"}}})
		if os.WriteFile(disk, data, 0o644) != nil {
			t.Fatal("写测试文件失败")
		}
		appleStorefrontArtistMu.Lock()
		savedPath := appleStorefrontArtistPath
		appleStorefrontArtistPath = disk
		appleStorefrontArtistMu.Unlock()
		t.Cleanup(func() {
			appleStorefrontArtistMu.Lock()
			appleStorefrontArtistPath = savedPath
			appleStorefrontArtistMu.Unlock()
		})
		appleStorefrontArtistMu.Lock()
		appleStorefrontArtistCache[key] = []string{"Cody Carpenter"}
		appleStorefrontArtistMu.Unlock()
		names, title, _ := appleStorefrontIdentitiesAndTitle(context.Background(), "Beyond", "灰色轨迹", "Control", 240, nil)
		if title != "" || len(names) != 0 {
			t.Errorf("曲名 %q 署名 %v,期望都空", title, names)
		}
		appleStorefrontArtistMu.Lock()
		cached, ok := appleStorefrontArtistCache[key]
		appleStorefrontArtistMu.Unlock()
		if !ok || len(cached) != 0 {
			t.Errorf("署名缓存该改成空: %v %v", cached, ok)
		}
		var f appleStorefrontArtistFile
		raw, _ := os.ReadFile(disk)
		if json.Unmarshal(raw, &f) != nil || len(f.Entries[key]) != 0 {
			t.Errorf("盘上那条该去掉: %s", raw)
		}
	})
}

func TestDropStaleStorefrontTitles(t *testing.T) {
	entries := map[string]string{
		"陈奕迅||我们不哭了":                      "Baby Song",
		"陈奕迅|6829|我们不哭了":                  "Baby Song",
		"beyond|control|灰色轨迹":             "The Thief",
		"mrsgreenapple|lilacsingle|lilac": "ライラック",
		"卫兰|mylove|一场误会":                  "一場誤會",
		"卫兰|mylove|大哥":                    "",
		"某某|专辑|":                          "",
	}
	if n := dropStaleStorefrontTitles(entries); n != 4 {
		t.Errorf("删了 %d 条,期望 4: %v", n, entries)
	}
	for _, k := range []string{"mrsgreenapple|lilacsingle|lilac", "卫兰|mylove|一场误会", "卫兰|mylove|大哥"} {
		if _, ok := entries[k]; !ok {
			t.Errorf("%q 不该删", k)
		}
	}
	if dropStaleStorefrontTitles(nil) != 0 {
		t.Error("nil 照常")
	}
	names := map[string][]string{"陈奕迅|": {"Eason Chan"}, "陈奕迅|6829": {"Eason Chan"}}
	if n := dropEmptyAlbumStorefrontEntries(names); n != 1 || len(names["陈奕迅|6829"]) != 1 {
		t.Errorf("署名缓存只该删专辑段为空的: %d %v", n, names)
	}
}

// 版本 4 的两份缓存读入时丢掉撞键的、译名方向的条目,其余照用。
func TestAppleStorefrontCachesMigrateFromV4(t *testing.T) {
	dir := t.TempDir()
	titlePath, artistPath := filepath.Join(dir, "title.json"), filepath.Join(dir, "artist.json")
	tdata, _ := json.Marshal(appleStorefrontTitleFile{Version: 4, Entries: map[string]string{
		"陈奕迅|6829|我们不哭了": "Baby Song", "陈奕迅||红玫瑰": "", "卫兰|mylove|一场误会": "一場誤會",
	}, Legacy: map[string]string{"beyond|control|灰色轨迹": "The Thief", "mrsgreenapple|lilacsingle|lilac": "ライラック"}})
	adata, _ := json.Marshal(appleStorefrontArtistFile{Version: 4, Entries: map[string][]string{
		"陈奕迅|": {"Eason Chan"}, "陈奕迅|6829": {"Eason Chan"}, "mrsgreenapple|lilacsingle": {"ミセス"},
		"beyond|control": {"Cody Carpenter"}, "gem邓紫棋|time": {"G.E.M. 鄧紫棋"},
	}})
	if os.WriteFile(titlePath, tdata, 0o644) != nil || os.WriteFile(artistPath, adata, 0o644) != nil {
		t.Fatal("写测试文件失败")
	}
	appleStorefrontTitleMu.Lock()
	savedCache, savedLegacy, savedPath, savedDirty := appleStorefrontTitleCache, appleStorefrontTitleLegacy, appleStorefrontTitlePath, appleStorefrontTitleDirty
	appleStorefrontTitleMu.Unlock()
	appleStorefrontArtistMu.Lock()
	savedNames, savedArtistPath, savedArtistDirty := appleStorefrontArtistCache, appleStorefrontArtistPath, appleStorefrontArtistDirty
	appleStorefrontArtistMu.Unlock()
	t.Cleanup(func() {
		appleStorefrontTitleMu.Lock()
		appleStorefrontTitleCache, appleStorefrontTitleLegacy, appleStorefrontTitlePath, appleStorefrontTitleDirty = savedCache, savedLegacy, savedPath, savedDirty
		appleStorefrontTitleMu.Unlock()
		appleStorefrontArtistMu.Lock()
		appleStorefrontArtistCache, appleStorefrontArtistPath, appleStorefrontArtistDirty = savedNames, savedArtistPath, savedArtistDirty
		appleStorefrontArtistMu.Unlock()
	})
	loadAppleStorefrontTitleCache(titlePath)
	loadAppleStorefrontArtistCache(artistPath)
	appleStorefrontTitleMu.Lock()
	_, baby := appleStorefrontTitleCache["陈奕迅|6829|我们不哭了"]
	_, empty := appleStorefrontTitleCache["陈奕迅||红玫瑰"]
	keep := appleStorefrontTitleCache["卫兰|mylove|一场误会"]
	_, thief := appleStorefrontTitleLegacy["beyond|control|灰色轨迹"]
	lilac := appleStorefrontTitleLegacy["mrsgreenapple|lilacsingle|lilac"]
	titleDirty := appleStorefrontTitleDirty
	appleStorefrontTitleMu.Unlock()
	if baby || empty || thief || keep != "一場誤會" || lilac != "ライラック" || !titleDirty {
		t.Errorf("曲名缓存迁移不对: baby=%v empty=%v thief=%v keep=%q lilac=%q dirty=%v", baby, empty, thief, keep, lilac, titleDirty)
	}
	appleStorefrontArtistMu.Lock()
	_, collided := appleStorefrontArtistCache["陈奕迅|"]
	eason := appleStorefrontArtistCache["陈奕迅|6829"]
	mga := appleStorefrontArtistCache["mrsgreenapple|lilacsingle"]
	_, cody := appleStorefrontArtistCache["beyond|control"]
	gem := appleStorefrontArtistCache["gem邓紫棋|time"]
	appleStorefrontArtistMu.Unlock()
	if collided || cody || len(eason) != 1 || len(mga) != 1 || len(gem) != 1 {
		t.Errorf("署名缓存迁移不对: collided=%v cody=%v eason=%v mga=%v gem=%v", collided, cody, eason, mga, gem)
	}
}

// 署名缓存里的署名跟键里连成一串的歌手段比:逐个人比,同一种文字的另一个名字不算。
func TestStorefrontCreditFitsKeyArtist(t *testing.T) {
	for _, c := range []struct {
		key, credit string
		want        bool
	}{
		{"陈奕迅", "Eason Chan", true},
		{"gem邓紫棋", "G.E.M. 鄧紫棋", true},
		{"rook1esnoozegodalys", "Rook1e, Alys & Snoozegod", true},
		{"michaeljacksonslash", "Michael Jackson", true},
		{"ericbenetfaithevans", "Eric Benét", true},
		{"万海东老韩很哇塞励志豪", "万海东, Old Han is amazing & 励志豪", true},
		{"beyond", "Cody Carpenter", false},
		{"邓紫棋", "邓丽君", false},
		{"beyond", "B & Y", false},
		{"beyond", "", false},
	} {
		if got := storefrontCreditFitsKeyArtist(c.key, c.credit); got != c.want {
			t.Errorf("storefrontCreditFitsKeyArtist(%q, %q) = %v, want %v", c.key, c.credit, got, c.want)
		}
	}
}
