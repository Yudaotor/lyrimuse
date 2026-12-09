package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"
)

func resetLBArtistRegions() {
	lbArtistRegionsLast.user, lbArtistRegionsLast.source, lbArtistRegionsLast.nextAt = "", time.Time{}, time.Time{}
}

// lbRegionsFixture:把共用样例拷进临时目录,返回输入、输出两个路径。
func lbRegionsFixture(t *testing.T) (string, string) {
	t.Helper()
	data, err := os.ReadFile("../shared/testdata/listenbrainz-artist-regions-input.json")
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	in := filepath.Join(dir, "in.json")
	if err := os.WriteFile(in, data, 0o644); err != nil {
		t.Fatal(err)
	}
	return in, filepath.Join(dir, "out.json")
}

// lbRegionsResolve:「周杰倫」认得是 mb-jay(跟 Jay Chou 同一人),其余只用行里自带的 mbid。
func lbRegionsResolve(name, known string) mbArtistIdentity {
	if name == "周杰倫" {
		return mbArtistIdentity{Mbid: "mb-jay"}
	}
	return mbArtistIdentity{Mbid: known}
}

func lbRegionsCountry(asked *[]string) func(ctx context.Context, mbid string) (string, int, error) {
	countries := map[string]string{"mb-prince": "US", "mb-jay": "TW", "mb-bjork": "IS"}
	return func(ctx context.Context, mbid string) (string, int, error) {
		*asked = append(*asked, mbid)
		return countries[mbid], 1, nil
	}
}

func readLBRegionsOut(t *testing.T, path string) lbArtistRegionsOutput {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read output: %v", err)
	}
	var out lbArtistRegionsOutput
	if err := json.Unmarshal(data, &out); err != nil {
		t.Fatal(err)
	}
	return out
}

func TestLBArtistRegionsFromSharedSample(t *testing.T) {
	resetArtistRegionsCache()
	resetLBArtistRegions()
	defer resetArtistRegionsCache()
	defer resetLBArtistRegions()
	in, outPath := lbRegionsFixture(t)
	var asked []string
	now := time.Unix(1_800_000_000, 0)
	look, ok := warmLBArtistRegions(context.Background(), now, "lbtester", in, outPath, 10, lbRegionsCountry(&asked), lbRegionsResolve)
	if !ok || look.recorded != 3 || look.pending {
		t.Fatalf("ok=%v look=%+v: 账号不分大小写对上,三个 mbid 都查到", ok, look)
	}
	if !reflect.DeepEqual(asked, []string{"mb-prince", "mb-jay", "mb-bjork"}) {
		t.Fatalf("asked = %v: 近期时段在前、播放多的在前,同一个 mbid 只查一次", asked)
	}
	out := readLBRegionsOut(t, outPath)
	if out.User != "LBTester" || len(out.Periods) != 3 {
		t.Fatalf("user=%q periods=%d", out.User, len(out.Periods))
	}
	month := out.Periods["1month"]
	want := []artistRegionsBucket{
		{Code: "US", Plays: 20, Artists: []string{"Prince"}},
		{Code: "TW", Plays: 15, Artists: []string{"周杰倫"}},
	}
	if !reflect.DeepEqual(month.Regions, want) {
		t.Fatalf("1month regions = %+v, want %+v: 合唱归首位并进 Prince,Jay Chou 和周杰倫并成一行、名字按定名池", month.Regions, want)
	}
	if month.Covered != 38 || month.Unresolved != 3 || !reflect.DeepEqual(month.UnresolvedArtists, []string{"无名氏"}) {
		t.Fatalf("1month covered/unresolved = %d/%d %v: 没有 mbid 的算「未查到」", month.Covered, month.Unresolved, month.UnresolvedArtists)
	}
	if month.TopArtists != artistRegionsTopArtists {
		t.Fatalf("top artists = %d: 卡底「按前 N 位」照 Last.fm 那份写", month.TopArtists)
	}
	if got := out.Periods["12month"].Regions; len(got) != 3 || got[0].Code != "US" || got[1].Code != "TW" || got[1].Plays != 50 || got[2].Code != "IS" {
		t.Fatalf("12month regions = %+v", got)
	}
	overall := out.Periods["overall"]
	if len(overall.Regions) != 2 || overall.Regions[0].Code != "TW" || overall.Regions[0].Plays != 120 || overall.Unresolved != 0 {
		t.Fatalf("overall = %+v: 行首「周杰倫」自己没带 mbid,按身份解析认出的那个查国家", overall)
	}
}

func TestLBArtistRegionsSkipsUnchangedInputUntilDue(t *testing.T) {
	resetArtistRegionsCache()
	resetLBArtistRegions()
	defer resetArtistRegionsCache()
	defer resetLBArtistRegions()
	in, outPath := lbRegionsFixture(t)
	var asked []string
	now := time.Unix(1_800_000_000, 0)
	if _, ok := warmLBArtistRegions(context.Background(), now, "LBTester", in, outPath, 10, lbRegionsCountry(&asked), lbRegionsResolve); !ok {
		t.Fatal("first round should run")
	}
	if _, ok := warmLBArtistRegions(context.Background(), now.Add(time.Minute), "LBTester", in, outPath, 10, lbRegionsCountry(&asked),
		lbRegionsResolve); ok {
		t.Fatal("输入没变、又没到下一轮,不该重跑(后台任务每 5 秒一拍)")
	}
	later := time.Now().Add(time.Hour)
	if err := os.Chtimes(in, later, later); err != nil {
		t.Fatal(err)
	}
	asked = nil
	look, ok := warmLBArtistRegions(context.Background(), now.Add(2*time.Minute), "LBTester", in, outPath, 10, lbRegionsCountry(&asked),
		lbRegionsResolve)
	if !ok || len(asked) != 0 || look.recorded != 0 {
		t.Fatalf("ok=%v asked=%v: App 写了新一版输入就重算,国家已查过的不再问", ok, asked)
	}
	if _, ok := warmLBArtistRegions(context.Background(), now.Add(2*time.Minute+artistRegionsCheckInterval), "LBTester", in, outPath, 10,
		lbRegionsCountry(&asked), lbRegionsResolve); !ok {
		t.Fatal("到了下一轮的时刻,输入没变也重跑(查过没登记的过一阵要再查)")
	}
}

func TestLBArtistRegionsIgnoresAnotherAccount(t *testing.T) {
	resetArtistRegionsCache()
	resetLBArtistRegions()
	defer resetArtistRegionsCache()
	defer resetLBArtistRegions()
	in, outPath := lbRegionsFixture(t)
	var asked []string
	if _, ok := warmLBArtistRegions(context.Background(), time.Unix(1_800_000_000, 0), "someone-else", in, outPath, 10,
		lbRegionsCountry(&asked), lbRegionsResolve); ok {
		t.Fatal("输入属于别的账号(App 换账号后还没重写),不该算")
	}
	if _, err := os.Stat(outPath); !os.IsNotExist(err) || len(asked) != 0 {
		t.Fatalf("stat=%v asked=%v: 不写结果、不联网", err, asked)
	}
}

func TestLBArtistRegionsBudgetLeavesPendingAndRetriesSoon(t *testing.T) {
	resetArtistRegionsCache()
	resetLBArtistRegions()
	defer resetArtistRegionsCache()
	defer resetLBArtistRegions()
	in, outPath := lbRegionsFixture(t)
	var asked []string
	now := time.Unix(1_800_000_000, 0)
	look, ok := warmLBArtistRegions(context.Background(), now, "LBTester", in, outPath, 1, lbRegionsCountry(&asked), lbRegionsResolve)
	if !ok || !look.pending || look.recorded != 1 {
		t.Fatalf("ok=%v look=%+v: 额度只够查一位", ok, look)
	}
	month := readLBRegionsOut(t, outPath).Periods["1month"]
	if month.Pending != 15 || !reflect.DeepEqual(month.PendingArtists, []string{"周杰倫"}) {
		t.Fatalf("pending = %d %v: 有 mbid 还没查到的算「查询中」", month.Pending, month.PendingArtists)
	}
	if _, ok := warmLBArtistRegions(context.Background(), now.Add(artistRegionsQuickRetry-time.Second), "LBTester", in, outPath, 1,
		lbRegionsCountry(&asked), lbRegionsResolve); ok {
		t.Fatal("还没到快速重试的时刻")
	}
	look, ok = warmLBArtistRegions(context.Background(), now.Add(artistRegionsQuickRetry), "LBTester", in, outPath, 10,
		lbRegionsCountry(&asked), lbRegionsResolve)
	if !ok || look.pending || !reflect.DeepEqual(asked, []string{"mb-prince", "mb-jay", "mb-bjork"}) {
		t.Fatalf("ok=%v look=%+v asked=%v: 额度用完 artistRegionsQuickRetry 后接着查剩下的", ok, look, asked)
	}
}

// 一行的显示名跟歌手榜一样按定名池(全部那一档)取,不按这一档里次数最多的写法。
func TestLBArtistRegionsMergeNamesFollowNamePool(t *testing.T) {
	rows := []topArtistsStdinRow{{Name: "TAFKAP", PlayCount: 10, Mbid: "mb-prince"}, {Name: "Prince", PlayCount: 5, Mbid: "mb-prince"}}
	pool := []topArtistsStdinRow{{Name: "Prince", PlayCount: 90, Mbid: "mb-prince"}, {Name: "TAFKAP", PlayCount: 3, Mbid: "mb-prince"}}
	bare, _ := lbArtistRegionsMerge(topArtistsStdinInput{Rows: rows}, lbRegionsResolve)
	named, mbids := lbArtistRegionsMerge(topArtistsStdinInput{Rows: rows, Names: pool}, lbRegionsResolve)
	if len(bare) != 1 || len(named) != 1 || bare[0].Name == "Prince" {
		t.Fatalf("bare = %+v, named = %+v: 两种写法要并成一行,且这一档自己挑的写法不是池里那个", bare, named)
	}
	if named[0].Name != "Prince" || named[0].PlayCount != 15 || mbids[0] != "mb-prince" {
		t.Fatalf("named = %+v mbids = %v, want Prince 15 mb-prince", named, mbids)
	}
}
