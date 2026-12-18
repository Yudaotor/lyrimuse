package main

import (
	"net/http"
	"net/url"
	"slices"
	"strings"
	"testing"
)

func withCatalogTitleForms(t *testing.T) {
	t.Helper()
	catalogTitleFormMu.Lock()
	saved := catalogTitleForms
	catalogTitleForms = map[string]string{}
	catalogTitleFormMu.Unlock()
	t.Cleanup(func() {
		catalogTitleFormMu.Lock()
		catalogTitleForms = saved
		catalogTitleFormMu.Unlock()
	})
}

func TestCatalogTitleFormWorth(t *testing.T) {
	for _, c := range []struct{ local, catalog, want string }{
		{"我们不哭了", "我們不哭了", "我們不哭了"},
		{"我们不哭了", " 我們不哭了 ", "我們不哭了"},
		{"我们不哭了", "我们不哭了", ""},
		{"我們不哭了", "我們不哭了", ""},
		{"我們不哭了", "我们不哭了", ""},
		{"我们不哭了", "Baby Song", ""},
		{"我们不哭了", "我們不哭了 (Live)", ""},
		{"Hello", "hello", ""},
		{"", "我們", ""},
		{"我们", "", ""},
	} {
		if got := catalogTitleFormWorth(c.local, c.catalog); got != c.want {
			t.Errorf("catalogTitleFormWorth(%q, %q) = %q, want %q", c.local, c.catalog, got, c.want)
		}
	}
}

func TestCatalogTitleFormNoteAndLookup(t *testing.T) {
	withCatalogTitleForms(t)
	noteCatalogTitleForm("我们不哭了", `68'29"`, "Baby Song")
	if got := catalogTitleFormFor("我们不哭了", `68'29"`); got != "" {
		t.Errorf("不是繁简写法不该记: %q", got)
	}
	noteCatalogTitleForm("我们不哭了", `68'29"`, "我們不哭了")
	if got := catalogTitleFormFor("我们不哭了", `68'29"`); got != "我們不哭了" {
		t.Errorf("该查到繁体写法: %q", got)
	}
	if got := catalogTitleFormFor("我們不哭了", `68'29"`); got != "" {
		t.Errorf("交给源的已经是繁体时不用再问: %q", got)
	}
	if got := catalogTitleFormFor("我们不哭了", "?"); got != "" {
		t.Errorf("别的专辑不该串: %q", got)
	}
	if got := catalogTitleFormFor("我们不哭了", ""); got != "" {
		t.Errorf("没专辑的不该串: %q", got)
	}
}

func TestPickAppleTitleSearchIdentitiesForm(t *testing.T) {
	results := []itunesResult{
		{TrackName: "我們不哭了", ArtistName: "Eason Chan, Miriam Yeung, Josie Ho & Gabriel Harrison", CollectionName: `68'29"`, TrackTimeMillis: 195667},
	}
	out, form := pickAppleTitleSearchIdentitiesAndForm(results, "陈奕迅", "我们不哭了", `68'29"`, 195.667, false)
	if form != "我們不哭了" || len(out) != 1 {
		t.Errorf("署名 %v 写法 %q", out, form)
	}
	other := []itunesResult{{TrackName: "我們不哭了", ArtistName: "林憶蓮", CollectionName: "X", TrackTimeMillis: 195667}}
	if _, form := pickAppleTitleSearchIdentitiesAndForm(other, "陈奕迅", "我们不哭了", "", 195.667, false); form != "" {
		t.Errorf("同一种文字的另一个人唱的不记: %q", form)
	}
	far := []itunesResult{{TrackName: "我們不哭了", ArtistName: "Eason Chan", CollectionName: "X", TrackTimeMillis: 260000}}
	if _, form := pickAppleTitleSearchIdentitiesAndForm(far, "陈奕迅", "我们不哭了", "", 195.667, false); form != "" {
		t.Errorf("时长对不上的不记: %q", form)
	}
	if got := pickAppleTitleSearchIdentities(results, "陈奕迅", "我们不哭了", `68'29"`, 195.667, false); len(got) != 1 {
		t.Errorf("旧入口照旧: %v", got)
	}
}

// LRCLIB 按繁体收录、本地是简体:Apple 目录记下繁体写法时再按它问一遍;没记、已经拿到对的时不多打请求。
func TestResolveLRCLIBLyricFormsCatalogTitleForm(t *testing.T) {
	handle := func(r *http.Request) (int, http.Header, string) {
		q := r.URL.Query()
		hit := q.Get("track_name") == "我們不哭了" && strings.HasPrefix(q.Get("artist_name"), "Eason Chan")
		switch {
		case r.URL.Path == "/api/get" && hit:
			return http.StatusOK, nil, `{"trackName":"我們不哭了","artistName":"Eason Chan","duration":196,"syncedLyrics":"` + lrclibSyncedFixture + `"}`
		case r.URL.Path == "/api/get":
			return http.StatusNotFound, nil, `{"statusCode":404,"name":"TrackNotFound"}`
		}
		return http.StatusOK, nil, `[]`
	}
	album := `68'29"`
	t.Run("记了繁体写法:多问一轮拿到", func(t *testing.T) {
		withCatalogTitleForms(t)
		f := withLRCLIBFake(t, handle)
		noteCatalogTitleForm("我们不哭了", album, "我們不哭了")
		r := resolveLRCLIBLyricForms(qqRoundCtx(), "Eason Chan", "我们不哭了", album, 195.667)
		if r.lyrics == "" || r.plainOnly {
			t.Fatalf("该拿到繁体那条: %+v", r)
		}
		reqs := f.requests()
		if len(reqs) != 4 {
			t.Errorf("请求 %d 个,期望 4(简体 get ×2 + search,繁体 get)", len(reqs))
		}
		last := reqs[len(reqs)-1].Query()
		if last.Get("track_name") != "我們不哭了" || last.Get("album_name") != "" {
			t.Errorf("繁体那一问: %v", last)
		}
	})
	t.Run("没记:不多打请求", func(t *testing.T) {
		withCatalogTitleForms(t)
		f := withLRCLIBFake(t, handle)
		if r := resolveLRCLIBLyricForms(qqRoundCtx(), "Eason Chan", "我们不哭了", album, 195.667); r.lyrics != "" {
			t.Errorf("没记写法不该拿到: %+v", r)
		}
		for _, u := range f.requests() {
			if u.Query().Get("track_name") == "我們不哭了" {
				t.Errorf("没记写法不该按繁体问: %v", u)
			}
		}
	})
	t.Run("按本地写法已经拿到:不多打请求", func(t *testing.T) {
		withCatalogTitleForms(t)
		f := withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
			if r.URL.Path == "/api/get" {
				return http.StatusOK, nil, `{"trackName":"我们不哭了","artistName":"Eason Chan","duration":196,"syncedLyrics":"` + lrclibSyncedFixture + `"}`
			}
			return http.StatusOK, nil, `[]`
		})
		noteCatalogTitleForm("我们不哭了", album, "我們不哭了")
		if r := resolveLRCLIBLyricForms(qqRoundCtx(), "Eason Chan", "我们不哭了", album, 195.667); r.lyrics == "" {
			t.Fatal("该拿到本地写法那条")
		}
		if n := len(f.requests()); n != 1 {
			t.Errorf("请求 %d 个,期望 1", n)
		}
	})
	t.Run("交给源的就是繁体、没查到:不再按同一写法问", func(t *testing.T) {
		withCatalogTitleForms(t)
		f := withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
			if r.URL.Path == "/api/get" {
				return http.StatusNotFound, nil, `{"statusCode":404,"name":"TrackNotFound"}`
			}
			return http.StatusOK, nil, `[]`
		})
		noteCatalogTitleForm("我们不哭了", album, "我們不哭了")
		ctx := withSearchQueryOriginal(qqRoundCtx(), "Eason Chan", "我們不哭了", album)
		resolveLRCLIBLyricForms(ctx, "Eason Chan", "我们不哭了", album, 195.667)
		n := 0
		for _, u := range f.requests() {
			if u.Query().Get("track_name") == "我們不哭了" {
				n++
			}
		}
		if n != 3 {
			t.Errorf("按繁体问了 %d 次,期望 3(原样写法那一轮)", n)
		}
	})
	t.Run("交给源的就是繁体:不重复问", func(t *testing.T) {
		withCatalogTitleForms(t)
		f := withLRCLIBFake(t, handle)
		noteCatalogTitleForm("我们不哭了", album, "我們不哭了")
		ctx := withSearchQueryOriginal(qqRoundCtx(), "Eason Chan", "我們不哭了", album)
		if r := resolveLRCLIBLyricForms(ctx, "Eason Chan", "我们不哭了", album, 195.667); r.lyrics == "" {
			t.Fatal("原样写法那一问该拿到")
		}
		n := 0
		for _, u := range f.requests() {
			if u.Query().Get("track_name") == "我們不哭了" {
				n++
			}
		}
		if n != 1 || slices.ContainsFunc(f.requests(), func(u *url.URL) bool { return u.Query().Get("track_name") == "我们不哭了" }) {
			t.Errorf("按繁体问了 %d 次,期望 1、拿到后不再按简体问", n)
		}
	})
}
