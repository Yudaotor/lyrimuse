package main

import (
	"context"
	"net/http"
	"net/url"
	"strings"
	"testing"
)

func withCatalogTitleForms(t *testing.T) {
	t.Helper()
	catalogTitleFormMu.Lock()
	saved := catalogTitleForms
	catalogTitleForms = map[string]catalogForm{}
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
	album := `68'29"`
	check := func(why, artist, title, album, wantArtist, wantTitle string) {
		t.Helper()
		if a, ti := catalogFormFor(artist, title, album); a != wantArtist || ti != wantTitle {
			t.Errorf("%s: 得到 (%q, %q),要 (%q, %q)", why, a, ti, wantArtist, wantTitle)
		}
	}
	noteCatalogTitleForm("我们不哭了", album, "Baby Song", "陳奕迅")
	check("歌名不是同一首的不记", "陈奕迅", "我们不哭了", album, "", "")
	noteCatalogTitleForm("我们不哭了", album, "我们不哭了", "陈奕迅")
	check("歌名署名都是简体的不记", "陈奕迅", "我们不哭了", album, "", "")
	noteCatalogTitleForm("我们不哭了", album, "我們不哭了", "陳奕迅")
	check("两栏一起记", "陈奕迅", "我们不哭了", album, "陳奕迅", "我們不哭了")
	check("别名轮的歌手跟目录署名对不上,只用歌名", "Eason Chan", "我们不哭了", album, "", "我們不哭了")
	check("交给源的已经是繁体时不用再问", "陳奕迅", "我們不哭了", album, "", "")
	check("别的专辑不串", "陈奕迅", "我们不哭了", "?", "", "")
	check("没专辑的不串", "陈奕迅", "我们不哭了", "", "", "")

	noteCatalogTitleForm("我们不哭了", album, "我们不哭了", "陳奕迅 & 楊千嬅")
	check("歌名不带繁体的不盖掉带的", "陈奕迅", "我们不哭了", album, "陳奕迅", "我們不哭了")
	noteCatalogTitleForm("我们不哭了", album, "我們不哭了", "Eason Chan")
	check("罗马字署名不盖掉繁体署名", "陈奕迅", "我们不哭了", album, "陳奕迅", "我們不哭了")

	noteCatalogTitleForm("十年", "", "十年", "陳奕迅")
	check("歌名没有繁简差别、署名有", "陈奕迅", "十年", "", "陳奕迅", "")
}

func TestPickAppleTitleSearchIdentitiesForm(t *testing.T) {
	results := []itunesResult{
		{TrackName: "我們不哭了", ArtistName: "Eason Chan, Miriam Yeung, Josie Ho & Gabriel Harrison", CollectionName: `68'29"`, TrackTimeMillis: 195667},
		{TrackName: "我們不哭了", ArtistName: "陳奕迅", CollectionName: `68'29"`, TrackTimeMillis: 195667},
	}
	out, form := pickAppleTitleSearchIdentitiesAndForm(results, "陈奕迅", "我们不哭了", `68'29"`, 195.667, false)
	if form != (catalogForm{"我們不哭了", "陳奕迅"}) || len(out) != 1 {
		t.Errorf("署名 %v 写法 %q", out, form)
	}
	simplified := []itunesResult{{TrackName: "十年", ArtistName: "陳奕迅", CollectionName: "X", TrackTimeMillis: 205000}}
	if _, form := pickAppleTitleSearchIdentitiesAndForm(simplified, "陈奕迅", "十年", "", 205, false); form != (catalogForm{"十年", "陳奕迅"}) {
		t.Errorf("只有署名是繁体时歌名填本地那份: %q", form)
	}
	other := []itunesResult{{TrackName: "我們不哭了", ArtistName: "林憶蓮", CollectionName: "X", TrackTimeMillis: 195667}}
	if _, form := pickAppleTitleSearchIdentitiesAndForm(other, "陈奕迅", "我们不哭了", "", 195.667, false); form != (catalogForm{}) {
		t.Errorf("同一种文字的另一个人唱的不记: %q", form)
	}
	far := []itunesResult{{TrackName: "我們不哭了", ArtistName: "Eason Chan", CollectionName: "X", TrackTimeMillis: 260000}}
	if _, form := pickAppleTitleSearchIdentitiesAndForm(far, "陈奕迅", "我们不哭了", "", 195.667, false); form != (catalogForm{}) {
		t.Errorf("时长对不上的不记: %q", form)
	}
	if got := pickAppleTitleSearchIdentities(results, "陈奕迅", "我们不哭了", `68'29"`, 195.667, false); len(got) != 1 {
		t.Errorf("旧入口照旧: %v", got)
	}
}

func TestGuessTraditional(t *testing.T) {
	for in, want := range map[string]string{
		"我怀念的": "我懷念的", "指纹": "指紋", "你以为我是谁": "你以為我是誰", "哪里都是你": "哪裡都是你", "想着你": "想著你",
		"七里香": "", "西西里": "", "十年": "", "Yesterday": "", "": "",
		"长发为君留": "長髮為君留", "发现": "發現", "皇后大道东": "皇后大道東", "后来": "後來", "等一分钟": "等一分鐘", "钟情": "鍾情",
	} {
		if got := guessTraditionalTitle(in); got != want {
			t.Errorf("歌名 %q → %q,要 %q", in, got, want)
		}
	}
	for in, want := range map[string]string{
		"孙燕姿": "孫燕姿", "杜宣达": "杜宣達", "卢广仲": "盧廣仲", "周杰伦": "周杰倫", "林俊杰": "林俊傑", "范晓萱": "范曉萱", "余佳运": "余佳運",
		"于文文": "", "郭采洁": "郭采潔", "岳云鹏": "岳雲鵬", "钟汉良": "鍾漢良", "游鸿明": "游鴻明", "王菲": "", "Eason Chan": "",
	} {
		if got := guessTraditionalArtist(in); got != want {
			t.Errorf("歌手 %q → %q,要 %q", in, got, want)
		}
	}
}

// 多问的那一种写法:目录写法优先、没有才猜;猜只在首轮、本地是简体中文时。
func TestLRCLIBTraditionalForm(t *testing.T) {
	withCatalogTitleForms(t)
	primary := context.Background()
	alias := withLyricQueryReason(primary, lyricQueryReasonAliasMissing)
	noteCatalogTitleForm("钟声", "", "鐘聲", "鐘鎮濤") // 目录署名跟猜的(鍾鎮濤)不同
	for _, c := range []struct {
		why           string
		ctx           context.Context
		artist, title string
		want          lrclibForm
	}{
		{"没有目录写法时两栏都猜", primary, "孙燕姿", "我怀念的", lrclibForm{"孫燕姿", "我懷念的"}},
		{"歌名没有繁简差别,只换歌手", primary, "陈奕迅", "十年", lrclibForm{"陳奕迅", "十年"}},
		{"歌手没有差别,只换歌名", primary, "王菲", "季候风", lrclibForm{"王菲", "季候風"}},
		{"两栏都没有差别", primary, "王菲", "旋木", lrclibForm{}},
		{"目录写法优先于猜的", primary, "钟镇涛", "钟声", lrclibForm{"鐘鎮濤", "鐘聲"}},
		{"别名轮不猜", alias, "孙燕姿", "我怀念的", lrclibForm{}},
		{"别名轮用目录里的歌名", alias, "Kenny Bee", "钟声", lrclibForm{"Kenny Bee", "鐘聲"}},
		{"带假名的不猜", primary, "国東", "のんびり", lrclibForm{}},
		{"带谚文的不猜", primary, "云", "바람", lrclibForm{}},
		{"本地标签本来是繁体的不猜", withSearchQueryOriginal(primary, "孫燕姿", "我懷念的", ""), "孙燕姿", "我怀念的", lrclibForm{}},
		{"本地标签是繁体、猜出来的字形不同也不猜", withSearchQueryOriginal(primary, "孫燕姿", "夢裏", ""), "孙燕姿", "梦里", lrclibForm{}},
		{"归一只动了标点的照猜", withSearchQueryOriginal(primary, "孙燕姿", "我怀念的´", ""), "孙燕姿", "我怀念的", lrclibForm{"孫燕姿", "我懷念的"}},
		{"目录写法跟原样写法相同,问过了", withSearchQueryOriginal(primary, "鐘鎮濤", "鐘聲", ""), "钟镇涛", "钟声", lrclibForm{}},
	} {
		if got := lrclibTraditionalForm(c.ctx, c.artist, c.title, ""); got != c.want {
			t.Errorf("%s: %q,要 %q", c.why, got, c.want)
		}
	}
}

// lrclibTraditionalOnly:库里只有「孫燕姿 (Yanzi Sun) - 我懷念的」,歌手、歌名的字形都对上才搜得到。
func lrclibTraditionalOnly(r *http.Request) (int, http.Header, string) {
	if r.URL.Path == "/api/get" {
		return http.StatusNotFound, nil, `{"statusCode":404,"name":"TrackNotFound"}`
	}
	if q := r.URL.Query(); q.Get("artist_name") == "孫燕姿" && strings.HasPrefix(q.Get("track_name"), "我懷念的") {
		return http.StatusOK, nil, `[{"trackName":"我懷念的","artistName":"孫燕姿 (Yanzi Sun)","albumName":"逆光","duration":289,"syncedLyrics":"` + lrclibSyncedFixture + `"}]`
	}
	return http.StatusOK, nil, `[]`
}

// LRCLIB 按繁体收录、本地是简体:歌手和歌名一起换成繁体多问一遍,最多多 2 个请求;已经拿到对的不多问。
func TestLRCLIBAsksTraditionalForm(t *testing.T) {
	ask := func(ctx context.Context, title string) lrclibResult {
		return lrclibLyric(ctx, "孙燕姿", title, "我的代表作", 289)
	}
	traditional := func(reqs []*url.URL) (n int) {
		for _, u := range reqs {
			if u.Query().Get("artist_name") == "孫燕姿" {
				n++
				if u.Query().Get("album_name") != "" {
					t.Errorf("繁体那一问不带专辑: %v", u)
				}
			}
		}
		return n
	}
	t.Run("猜的写法拿到", func(t *testing.T) {
		withCatalogTitleForms(t)
		f := withLRCLIBFake(t, lrclibTraditionalOnly)
		r := ask(qqRoundCtx(), "我怀念的")
		if r.lyrics == "" || r.plainOnly || r.title != "我懷念的" {
			t.Fatalf("该拿到繁体那条: %+v", r)
		}
		if n := len(f.requests()); n != 5 || traditional(f.requests()) != 2 {
			t.Errorf("请求 %d 个、繁体 %d 个,期望 5 和 2", n, traditional(f.requests()))
		}
	})
	t.Run("带括号的歌名也只多 2 个", func(t *testing.T) {
		for _, title := range []string{"我怀念的 (2015 Remaster)", "我怀念的 (feat. A) - 2015 Remaster"} {
			withCatalogTitleForms(t)
			f := withLRCLIBFake(t, lrclibTraditionalOnly)
			if r := ask(qqRoundCtx(), title); r.lyrics == "" {
				t.Errorf("%s: 去括号那种写法该搜到", title)
			}
			if n := traditional(f.requests()); n != 2 {
				t.Errorf("%s: 繁体问了 %d 次,期望 2", title, n)
			}
		}
	})
	t.Run("本地写法已经拿到:不多问", func(t *testing.T) {
		withCatalogTitleForms(t)
		f := withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
			return http.StatusOK, nil, `{"trackName":"我怀念的","artistName":"孙燕姿","duration":289,"syncedLyrics":"` + lrclibSyncedFixture + `"}`
		})
		if r := ask(qqRoundCtx(), "我怀念的"); r.lyrics == "" || len(f.requests()) != 1 {
			t.Errorf("该一次拿到: %+v,请求 %d 个", r, len(f.requests()))
		}
	})
	t.Run("繁体那份更差时留本地那份", func(t *testing.T) {
		withCatalogTitleForms(t)
		withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
			if r.URL.Path == "/api/get" && r.URL.Query().Get("artist_name") == "孙燕姿" {
				return http.StatusOK, nil, `{"trackName":"我怀念的","artistName":"孙燕姿","duration":289,"plainLyrics":"本地"}`
			}
			if r.URL.Path == "/api/get" {
				return http.StatusOK, nil, `{"trackName":"我懷念的","artistName":"孫燕姿","duration":289,"plainLyrics":"繁體"}`
			}
			return http.StatusOK, nil, `[]`
		})
		if r := ask(qqRoundCtx(), "我怀念的"); r.lyrics != "本地" {
			t.Errorf("同样是纯文本时留本地写法那份: %+v", r)
		}
	})
	t.Run("原样写法就是繁体:不重复问", func(t *testing.T) {
		withCatalogTitleForms(t)
		f := withLRCLIBFake(t, lrclibTraditionalOnly)
		noteCatalogTitleForm("我怀念的", "我的代表作", "我懷念的", "孫燕姿")
		if r := ask(withSearchQueryOriginal(qqRoundCtx(), "孫燕姿", "我懷念的", "我的代表作"), "我怀念的"); r.lyrics == "" {
			t.Fatal("原样写法那一问该拿到")
		}
		if n := len(f.requests()); n != 3 {
			t.Errorf("请求 %d 个,期望 3(原样写法三级)", n)
		}
	})
}

// 首轮跟目录查询并发:先按猜的写法问成查无,之后目录给了另一种写法时,只补问那一种;同一种写法不再问。
func TestLRCLIBNoneCacheReasksNewForm(t *testing.T) {
	withCatalogTitleForms(t)
	f := withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
		if r.URL.Path == "/api/get" {
			if r.URL.Query().Get("track_name") == "鍾聲" {
				return http.StatusOK, nil, `{"trackName":"鍾聲","artistName":"孫燕姿","duration":200,"syncedLyrics":"` + lrclibSyncedFixture + `"}`
			}
			return http.StatusNotFound, nil, `{"statusCode":404,"name":"TrackNotFound"}`
		}
		return http.StatusOK, nil, `[]`
	})
	ask := func() (lrclibResult, int) {
		before := len(f.requests())
		r := lrclibLyric(qqRoundCtx(), "孙燕姿", "钟声", "专辑", 200)
		return r, len(f.requests()) - before
	}
	if r, n := ask(); r.lyrics != "" || n != 5 {
		t.Fatalf("首轮该查无、问 5 次: %+v,%d 次", r, n)
	}
	if r, n := ask(); r.lyrics != "" || n != 0 {
		t.Errorf("问过的写法不再问: %+v,%d 次", r, n)
	}
	noteCatalogTitleForm("钟声", "专辑", "鍾聲", "孫燕姿")
	if r, n := ask(); r.lyrics == "" || n != 1 {
		t.Errorf("目录给了新写法,只补问它: %+v,%d 次", r, n)
	}
	if r, n := ask(); r.lyrics == "" || n != 0 {
		t.Errorf("拿到之后走结果缓存: %+v,%d 次", r, n)
	}
}

// 存着的是纯文本兜底时,有了没问过的写法也补问;补问没拿到更好的,仍交回那份兜底。
func TestLRCLIBPlainFallbackReasksNewForm(t *testing.T) {
	withCatalogTitleForms(t)
	f := withLRCLIBFake(t, func(r *http.Request) (int, http.Header, string) {
		if r.URL.Path == "/api/get" && r.URL.Query().Get("track_name") == "钟声" {
			return http.StatusOK, nil, `{"trackName":"钟声","artistName":"孙燕姿","duration":200,"plainLyrics":"纯文本"}`
		}
		if r.URL.Path == "/api/get" {
			return http.StatusNotFound, nil, `{"statusCode":404,"name":"TrackNotFound"}`
		}
		return http.StatusOK, nil, `[]`
	})
	if r := lrclibLyric(qqRoundCtx(), "孙燕姿", "钟声", "专辑", 200); r.lyrics != "纯文本" {
		t.Fatalf("该是纯文本兜底: %+v", r)
	}
	noteCatalogTitleForm("钟声", "专辑", "鍾聲", "孫燕姿")
	before := len(f.requests())
	if r := lrclibLyric(qqRoundCtx(), "孙燕姿", "钟声", "专辑", 200); r.lyrics != "纯文本" || len(f.requests())-before != 2 {
		t.Errorf("补问 2 次、仍是那份兜底: %+v,%d 次", r, len(f.requests())-before)
	}
	before = len(f.requests())
	if r := lrclibLyric(qqRoundCtx(), "孙燕姿", "钟声", "专辑", 200); r.lyrics != "纯文本" || len(f.requests()) != before {
		t.Errorf("问过之后不再问: %+v", r)
	}
}
