package main

import (
	"encoding/json"
	"os"
	"reflect"
	"strconv"
	"strings"
	"testing"
)

// -stdin:ListenBrainz 歌手榜交给引擎按 Last.fm 歌手榜同一套判据合并。判据只有引擎这一份,App 只管喂行、读结果,
// 形状两边用同一个共用样例钉住。

type topArtistsStdinSample struct {
	Limit  int                   `json:"limit"`
	Input  json.RawMessage       `json:"input"`
	Output topArtistsStdinOutput `json:"output"`
}

func readTopArtistsStdinSample(t *testing.T) topArtistsStdinSample {
	t.Helper()
	data, err := os.ReadFile("../shared/testdata/top-artists-stdin.json")
	if err != nil {
		t.Fatal(err)
	}
	var s topArtistsStdinSample
	if err := json.Unmarshal(data, &s); err != nil {
		t.Fatal(err)
	}
	return s
}

func withStdin(t *testing.T, body string) {
	t.Helper()
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	saved := os.Stdin
	os.Stdin = r
	t.Cleanup(func() { os.Stdin = saved; r.Close() })
	go func() {
		w.WriteString(body)
		w.Close()
	}()
}

func TestTopArtistsCLIStdinSample(t *testing.T) {
	useCLIConfigDir(t, map[string]string{}) // 没配 Last.fm 也要能用
	savedCacheOnly, savedIdentity, savedAlias, savedQQ := artistCanonicalCacheOnly, artistIdentityPath, artistAliasPath, qqArtistNamePath
	t.Cleanup(func() {
		artistCanonicalCacheOnly, artistIdentityPath, artistAliasPath, qqArtistNamePath = savedCacheOnly, savedIdentity, savedAlias, savedQQ
	})
	sample := readTopArtistsStdinSample(t)
	withStdin(t, string(sample.Input))

	out := captureStdout(t, func() { runTopArtistsCLI([]string{"-stdin", "-limit", strconv.Itoa(sample.Limit)}) })

	var got topArtistsStdinOutput
	if err := json.Unmarshal([]byte(out), &got); err != nil {
		t.Fatalf("stdout 不是约定的形状: %v %q", err, out)
	}
	if !reflect.DeepEqual(got, sample.Output) {
		t.Errorf("共用样例:\ngot  %s\nwant %+v", out, sample.Output)
	}
}

func TestMergeTopArtistsInput(t *testing.T) {
	savedCacheOnly := artistCanonicalCacheOnly
	artistCanonicalCacheOnly = true
	t.Cleanup(func() { artistCanonicalCacheOnly = savedCacheOnly })
	rows := []topArtistsStdinRow{
		{Name: "Prince", PlayCount: 100},
		{Name: "周杰伦", PlayCount: 30},
		{Name: "Prince & The Revolution", PlayCount: 12},
		{Name: "周杰倫", PlayCount: 3},
	}

	t.Run("没有上一期不出名次", func(t *testing.T) {
		got := mergeTopArtistsInput(topArtistsStdinInput{Rows: rows}, 10, cacheOnlyArtistIdentity)
		if len(got.Rows) != 2 || got.Rows[0].PlayCount != 112 || got.Rows[1].PlayCount != 33 {
			t.Fatalf("合唱串归第一位、繁简并: %+v", got.Rows)
		}
		if !reflect.DeepEqual(got.Rows[0].Members, []int{0, 2}) || !reflect.DeepEqual(got.Rows[1].Members, []int{1, 3}) {
			t.Errorf("成员是输入行下标、按输入顺序: %+v", got.Rows)
		}
		for _, r := range got.Rows {
			if r.PrevRank != nil {
				t.Errorf("没有上一期时不该有名次: %+v", r)
			}
		}
	})

	t.Run("上一期为空数组:都算新上榜", func(t *testing.T) {
		empty := []topArtistsStdinRow{}
		got := mergeTopArtistsInput(topArtistsStdinInput{Rows: rows, Previous: &empty}, 10, cacheOnlyArtistIdentity)
		for _, r := range got.Rows {
			if r.PrevRank == nil || *r.PrevRank != 0 {
				t.Errorf("上一期没有这位歌手应是 0: %+v", r)
			}
		}
	})

	t.Run("合并后才排进前 limit", func(t *testing.T) {
		in := topArtistsStdinInput{Rows: []topArtistsStdinRow{
			{Name: "A", PlayCount: 10}, {Name: "B", PlayCount: 9}, {Name: "周杰伦", PlayCount: 8}, {Name: "周杰倫", PlayCount: 7},
		}}
		got := mergeTopArtistsInput(in, 2, cacheOnlyArtistIdentity)
		if len(got.Rows) != 2 || got.Rows[0].Name != "周杰伦" || got.Rows[0].PlayCount != 15 || got.Rows[1].Name != "A" {
			t.Errorf("先合并再截断: %+v", got.Rows)
		}
	})

	t.Run("同一个 MBID 并成一行", func(t *testing.T) {
		in := topArtistsStdinInput{Rows: []topArtistsStdinRow{
			{Name: "Hikaru Utada", PlayCount: 10, Mbid: "m-utada"}, {Name: "宇多田ヒカル", PlayCount: 4, Mbid: "m-utada"},
		}}
		got := mergeTopArtistsInput(in, 10, cacheOnlyArtistIdentity)
		if len(got.Rows) != 1 || got.Rows[0].PlayCount != 14 {
			t.Errorf("同一个 MBID 应并: %+v", got.Rows)
		}
	})
}

func TestTopArtistsCLIStdinRejectsGarbage(t *testing.T) {
	_, err := topArtistsFromReader(strings.NewReader("not json"), 10, cacheOnlyArtistIdentity)
	if err == nil {
		t.Error("读不出的输入应报错,不能当空榜输出")
	}
}
