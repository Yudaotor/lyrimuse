package main

import (
	"encoding/json"
	"os"
	"testing"
)

// 全大写判据两边一份:App 的 ChartMerge.nameShouts(专辑 / 歌曲榜)读同一份样例。
func TestArtistNameShoutsSample(t *testing.T) {
	data, err := os.ReadFile("../shared/testdata/name-shouts.json")
	if err != nil {
		t.Fatal(err)
	}
	var cases []struct {
		Name   string `json:"name"`
		Shouts bool   `json:"shouts"`
	}
	if err := json.Unmarshal(data, &cases); err != nil {
		t.Fatal(err)
	}
	if len(cases) < 5 {
		t.Fatalf("样例太少: %d", len(cases))
	}
	for _, c := range cases {
		if got := artistNameShouts(c.Name); got != c.Shouts {
			t.Errorf("artistNameShouts(%q) = %v, want %v", c.Name, got, c.Shouts)
		}
	}
}

func TestMergeAliasedArtistBucketsDisplayName(t *testing.T) {
	merge := func(entries []lastfmChartEntry, canonical []string) []mergedArtist {
		out, _ := mergeAliasedArtistBucketsCanonical(entries, canonical, cacheOnlyArtistIdentity, artistMergeNameKey, artistMergeDisplayName)
		return out
	}
	savedCacheOnly := artistCanonicalCacheOnly
	artistCanonicalCacheOnly = true
	t.Cleanup(func() { artistCanonicalCacheOnly = savedCacheOnly })

	t.Run("只差大小写不挑全大写的,次数多也一样", func(t *testing.T) {
		got := merge([]lastfmChartEntry{{Name: "PRINCE", PlayCount: 300}, {Name: "Prince", PlayCount: 20}}, nil)
		if len(got) != 1 || got[0].Name != "Prince" || got[0].PlayCount != 320 {
			t.Errorf("%+v", got)
		}
	})
	t.Run("当前写法不是全大写就不换", func(t *testing.T) {
		got := merge([]lastfmChartEntry{{Name: "Prince", PlayCount: 30}, {Name: "prince", PlayCount: 5}}, nil)
		if len(got) != 1 || got[0].Name != "Prince" {
			t.Errorf("%+v", got)
		}
	})
	t.Run("不是只差大小写的写法不换", func(t *testing.T) {
		got := merge([]lastfmChartEntry{{Name: "BTS", PlayCount: 30, Mbid: "m-bts"}, {Name: "Bangtan Boys", PlayCount: 5, Mbid: "m-bts"}}, nil)
		if len(got) != 1 || got[0].Name != "BTS" {
			t.Errorf("%+v", got)
		}
	})
	t.Run("规范名取桶里第一个带的", func(t *testing.T) {
		got := merge([]lastfmChartEntry{{Name: "PRINCE", PlayCount: 30, Mbid: "m"}, {Name: "Prince Rogers Nelson", PlayCount: 5, Mbid: "m"}},
			[]string{"Prince", "Prince Rogers Nelson"})
		if len(got) != 1 || got[0].Name != "Prince" {
			t.Errorf("%+v", got)
		}
	})
	t.Run("全大写没有别的写法就照用", func(t *testing.T) {
		got := merge([]lastfmChartEntry{{Name: "DAY6", PlayCount: 3}}, nil)
		if len(got) != 1 || got[0].Name != "DAY6" {
			t.Errorf("%+v", got)
		}
	})
	t.Run("服务端规范名排在桶里写法之前", func(t *testing.T) {
		got := merge([]lastfmChartEntry{{Name: "PRINCE", PlayCount: 30, Mbid: "m"}}, []string{"Prince"})
		if len(got) != 1 || got[0].Name != "Prince" {
			t.Errorf("%+v", got)
		}
	})
	t.Run("中文单人写法排在服务端规范名之前", func(t *testing.T) {
		got := merge([]lastfmChartEntry{{Name: "Leah Dou", PlayCount: 60, Mbid: "m-leah"}, {Name: "窦靖童", PlayCount: 6, Mbid: "m-leah"}},
			[]string{"Leah Dou", ""})
		if len(got) != 1 || got[0].Name != "窦靖童" {
			t.Errorf("%+v", got)
		}
	})
	t.Run("不给规范名同 mergeAliasedArtistBuckets", func(t *testing.T) {
		entries := []lastfmChartEntry{{Name: "Michael Jackson", PlayCount: 50}, {Name: "Beta", PlayCount: 3}}
		a, _ := mergeAliasedArtistBuckets(entries, cacheOnlyArtistIdentity, artistMergeNameKey, artistMergeDisplayName)
		if b := merge(entries, nil); len(a) != len(b) || a[0].Name != b[0].Name {
			t.Errorf("%+v vs %+v", a, b)
		}
	})
}

func TestTopArtistsStdinNamesPool(t *testing.T) {
	savedCacheOnly := artistCanonicalCacheOnly
	artistCanonicalCacheOnly = true
	t.Cleanup(func() { artistCanonicalCacheOnly = savedCacheOnly })
	rows := []topArtistsStdinRow{{Name: "Michael Jackson", PlayCount: 40, Mbid: "m-mj", Canonical: "Michael Jackson"}, {Name: "Beta", PlayCount: 5}}
	names := []topArtistsStdinRow{
		{Name: "Michael Jackson", PlayCount: 400, Mbid: "m-mj", Canonical: "Michael Jackson"},
		{Name: "迈克尔·杰克逊", PlayCount: 14},
		{Name: "Gamma", PlayCount: 3},
	}
	t.Run("本期只有英文写法,名字沿用全部档的中文写法", func(t *testing.T) {
		// 两种写法要靠身份缓存才并得上:这里直接给同一个 MBID。
		names[1].Mbid = "m-mj"
		got := mergeTopArtistsInput(topArtistsStdinInput{Rows: rows, Names: names}, 10, cacheOnlyArtistIdentity)
		if len(got.Rows) != 2 || got.Rows[0].Name != "迈克尔·杰克逊" || got.Rows[0].PlayCount != 40 {
			t.Errorf("%+v", got.Rows)
		}
		if got.Rows[1].Name != "Beta" {
			t.Errorf("全部档里没有的照本期自己挑: %+v", got.Rows[1])
		}
	})
	t.Run("不给全部档照本期自己挑", func(t *testing.T) {
		got := mergeTopArtistsInput(topArtistsStdinInput{Rows: rows}, 10, cacheOnlyArtistIdentity)
		if got.Rows[0].Name != "Michael Jackson" {
			t.Errorf("%+v", got.Rows)
		}
	})
}
