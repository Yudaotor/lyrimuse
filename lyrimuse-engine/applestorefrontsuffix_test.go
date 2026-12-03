package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestAppleStorefrontAlbumScoreSameReleaseSuffix(t *testing.T) {
	cases := []struct {
		candidate, local string
		want             int
	}{
		{"クスシキ - Single", "KUSUSHIKI - Single", 1},
		{"ベルベットの詩 - EP", "Velvet - EP", 1},
		{"クスシキ - single", "KUSUSHIKI - Single", 1},
		{"クスシキ  - Single", "KUSUSHIKI - Single", 1},
		{"クスシキ - EP", "KUSUSHIKI - Single", 0},
		{"クスシキ", "KUSUSHIKI - Single", 0},
		{"クスシキ - Single", "KUSUSHIKI", 0},
		{" - Single", "KUSUSHIKI - Single", 0},
		{"Lilac - Single", "Lilac - Single", 200},
		{"Lilac", "Lilac - Single", 100},
		{"Halo - Single", "Single Ladies", 0},
	}
	for _, c := range cases {
		if got := appleStorefrontAlbumScore(c.candidate, c.local); got != c.want {
			t.Errorf("appleStorefrontAlbumScore(%q, %q) = %d, want %d", c.candidate, c.local, got, c.want)
		}
	}
}

// 本地标签是罗马字、原产地商店里同一张单曲写成日文:两边只共享「 - Single」后缀,仍要定位到这张单曲、按时长取回日文曲名。
func TestAppleStorefrontLocatesCrossScriptSingleBySuffix(t *testing.T) {
	const jpSearch = `{"results":[{"collectionName":"クスシキ - Single","collectionId":1804230382,"artistName":"Mrs. GREEN APPLE","trackName":"クスシキ","trackTimeMillis":188348}]}`
	const jpTracks = `{"results":[{"wrapperType":"collection","collectionName":"クスシキ - Single"},` +
		`{"wrapperType":"track","trackName":"クスシキ","collectionName":"クスシキ - Single","artistName":"Mrs. GREEN APPLE","trackTimeMillis":188348}]}`
	withStorefrontFake(t,
		func(country string) (int, string) {
			if country == "JP" {
				return 200, jpSearch
			}
			return 200, `{"results":[]}`
		},
		func(country string) (int, string) {
			if country == "JP" {
				return 200, jpTracks
			}
			return 200, `{"results":[]}`
		})
	samples := []string{"摩訶不思議だ\u3000言霊は誠か"}
	_, got, complete := appleStorefrontIdentitiesAndTitle(context.Background(),
		"Mrs. GREEN APPLE", "KUSUSHIKI", "KUSUSHIKI - Single", 188.348, samples)
	if got != "クスシキ" || !complete {
		t.Fatalf("应从 JP 商店的同名后缀单曲取回日文曲名,实得 %q complete=%v", got, complete)
	}
}

// suffixSingle:搜索结果 / 曲目表里的一张单曲(专辑 id、专辑名、唯一一首的曲名和时长,秒)。
type suffixSingle struct {
	id    int64
	album string
	title string
	secs  float64
	by    string
}

func (x suffixSingle) song() string {
	by := x.by
	if by == "" {
		by = "Mrs. GREEN APPLE"
	}
	return fmt.Sprintf(`{"wrapperType":"track","collectionName":%q,"collectionId":%d,"artistName":%q,"trackName":%q,"trackTimeMillis":%.0f}`,
		x.album, x.id, by, x.title, x.secs*1000)
}

// withSuffixSingles:JP 商店按「歌手 + 专辑名」搜出这几张单曲(按给的顺序),lookup 按专辑 id 回那一张的曲目表;
// 交回问过哪些专辑 id。
func withSuffixSingles(t *testing.T, singles ...suffixSingle) *[]string {
	t.Helper()
	var looked []string
	var songs []string
	for _, x := range singles {
		songs = append(songs, x.song())
	}
	withStorefrontFakeByID(t,
		func(country string) (int, string) {
			if country == "JP" {
				return 200, `{"results":[` + strings.Join(songs, ",") + `]}`
			}
			return 200, `{"results":[]}`
		},
		func(country, id string) (int, string) {
			looked = append(looked, id)
			for _, x := range singles {
				if country == "JP" && fmt.Sprint(x.id) == id {
					return 200, `{"results":[{"wrapperType":"collection","collectionName":"` + x.album + `"},` + x.song() + `]}`
				}
			}
			return 200, `{"results":[]}`
		})
	return &looked
}

var suffixSamples = []string{"摩訶不思議だ\u3000言霊は誠か"}

// 同一位歌手好几张「 - Single」都只靠后缀同分、排第一的是另一首(时长对不上):不取第一张,按搜索结果里的曲目挑到真正那张。
func TestAppleStorefrontSuffixTiePicksTheMatchingSingle(t *testing.T) {
	looked := withSuffixSingles(t,
		suffixSingle{id: 11, album: "ダーリン - Single", title: "ダーリン", secs: 243},
		suffixSingle{id: 22, album: "クスシキ - Single", title: "クスシキ", secs: 188.348},
	)
	_, got, _ := appleStorefrontIdentitiesAndTitle(context.Background(),
		"Mrs. GREEN APPLE", "KUSUSHIKI", "KUSUSHIKI - Single", 188.348, suffixSamples)
	if got != "クスシキ" {
		t.Fatalf("应定位到时长对得上的那张单曲,实得 %q(问过 %v)", got, *looked)
	}
	if fmt.Sprint(*looked) != "[22]" {
		t.Fatalf("只取那一张的曲目表,实际问过 %v", *looked)
	}
}

// 排第一的另一张单曲时长也在跨文字容差(4 秒)内:取时长最近的那张,不按排序取第一张。
func TestAppleStorefrontSuffixTiePrefersTheClosestDuration(t *testing.T) {
	withSuffixSingles(t,
		suffixSingle{id: 11, album: "ダーリン - Single", title: "ダーリン", secs: 191},
		suffixSingle{id: 22, album: "クスシキ - Single", title: "クスシキ", secs: 188.348},
	)
	_, got, _ := appleStorefrontIdentitiesAndTitle(context.Background(),
		"Mrs. GREEN APPLE", "KUSUSHIKI", "KUSUSHIKI - Single", 188.348, suffixSamples)
	if got != "クスシキ" {
		t.Fatalf("应取时长最近的那张,实得 %q", got)
	}
}

// 别人的翻唱单曲排在前面、时长几乎一样:署名对得上本地的那张优先(真实 JP 商店的搜索结果就是这个形状)。
func TestAppleStorefrontSuffixTiePrefersTheLocalArtist(t *testing.T) {
	looked := withSuffixSingles(t,
		suffixSingle{id: 44, album: "クスシキ (Cover) - Single", title: "クスシキ (Cover)", secs: 188.348, by: "Cover Singer"},
		suffixSingle{id: 22, album: "クスシキ - Single", title: "クスシキ", secs: 188.6},
		suffixSingle{id: 55, album: "クスシキ (Cover) - Single", title: "クスシキ (Cover)", secs: 188.261, by: "Another Cover"},
	)
	_, got, _ := appleStorefrontIdentitiesAndTitle(context.Background(),
		"Mrs. GREEN APPLE", "KUSUSHIKI", "KUSUSHIKI - Single", 188.348, suffixSamples)
	if got != "クスシキ" || fmt.Sprint(*looked) != "[22]" {
		t.Fatalf("应定位到本人那张,实得 %q、问过 %v", got, *looked)
	}
}

// 本地署名、曲名都是罗马字,JP 商店里同一歌手的几张单曲曲名全是日文、署名也都对不上本地:只剩跨文字 + 时长。
// 两张都在 4 秒内、离本地的误差差不到 0.5 秒时分不出是哪首,这个商店当没定位到(不取曲目表);差 0.5 秒以上取近的那张。
func TestAppleStorefrontSuffixTieAbstainsWhenTwoCrossScriptSinglesAreAsClose(t *testing.T) {
	for _, c := range []struct {
		name    string
		other   float64
		want    string
		wantAsk string
	}{
		{"within the margin", 188.648, "", "[]"},
		{"clear winner", 189.348, "クスシキ", "[22]"},
	} {
		t.Run(c.name, func(t *testing.T) {
			looked := withSuffixSingles(t,
				suffixSingle{id: 11, album: "ダーリン - Single", title: "ダーリン", secs: c.other, by: "ミセス"},
				suffixSingle{id: 22, album: "クスシキ - Single", title: "クスシキ", secs: 188.448, by: "ミセス"},
			)
			_, got, _ := appleStorefrontIdentitiesAndTitle(context.Background(),
				"Mrs. GREEN APPLE", "KUSUSHIKI", "KUSUSHIKI - Single", 188.348, suffixSamples)
			if got != c.want || fmt.Sprint(*looked) != c.wantAsk {
				t.Fatalf("got %q, looked up %v; want %q, %s", got, *looked, c.want, c.wantAsk)
			}
		})
	}
}

// 冠军曲名跟本地一样(有曲名证据)时不弃权,同署名档里另一张曲名不同、时长同样近也照取。
func TestAppleStorefrontSuffixPickKeepsASameTitleWinner(t *testing.T) {
	cands := []itunesResult{
		{CollectionID: 11, CollectionName: "Other - Single", ArtistName: "Band", TrackName: "Other", TrackTimeMillis: 200100},
		{CollectionID: 22, CollectionName: "Song - Single", ArtistName: "Band", TrackName: "Song", TrackTimeMillis: 200000},
	}
	if got := appleStorefrontSuffixPick("Band", "Song", 200, cands); got != 22 {
		t.Fatalf("pick = %d, want the same-title single 22", got)
	}
}

// 只靠后缀定位到的单曲是别人的:署名不收作别名(本地署名对不上、也认不出是同一份录音换了写法)。
func TestAppleStorefrontSuffixOnlySingleByAnotherArtistIsNotAnAlias(t *testing.T) {
	withSuffixSingles(t,
		suffixSingle{id: 33, album: "ベルベット - EP", title: "ベルベット", secs: 201, by: "Someone Else"},
	)
	names, _, _ := appleStorefrontIdentitiesAndTitle(context.Background(),
		"Velvet Band", "Velvet Song", "Velvet - EP", 202, suffixSamples)
	for _, n := range names {
		if n == "Someone Else" {
			t.Fatalf("别人的同后缀 EP 不该收作别名:%v", names)
		}
	}
}

// 曲名缓存版本 3 读入:专辑名带「 - Single」「 - EP」的空结论丢掉等重查(当时只靠后缀定位不到原产地商店那张),
// 别的空结论、查到的曲名、Legacy 原样;版本 2 同样丢。存盘写成当前版本。
func TestAppleStorefrontTitleCacheDropsEmptySingleConclusions(t *testing.T) {
	single := normLoose("Mrs. GREEN APPLE") + "|" + normLoose("KUSUSHIKI - Single") + "|" + normLoose("KUSUSHIKI")
	ep := normLoose("Some Band") + "|" + normLoose("Velvet - EP") + "|" + normLoose("Velvet")
	album := normLoose("Khalil Fong") + "|" + normLoose("Some Album") + "|" + normLoose("Black Hole")
	found := normLoose("Someone") + "|" + normLoose("Lilac - Single") + "|" + normLoose("Lilac")
	for _, version := range []int{2, 3} {
		path := filepath.Join(t.TempDir(), "title-cache.json")
		data, _ := json.Marshal(appleStorefrontTitleFile{Version: version,
			Entries: map[string]string{single: "", ep: "", album: "", found: "ライラック"},
			Legacy:  map[string]string{"old|legacy|x": "旧"}})
		if err := os.WriteFile(path, data, 0o644); err != nil {
			t.Fatal(err)
		}
		savedCache, savedLegacy, savedPath, savedDirty := appleStorefrontTitleCache, appleStorefrontTitleLegacy, appleStorefrontTitlePath, appleStorefrontTitleDirty
		loadAppleStorefrontTitleCache(path)
		_, hasSingle := appleStorefrontTitleCache[single]
		_, hasEP := appleStorefrontTitleCache[ep]
		_, hasAlbum := appleStorefrontTitleCache[album]
		if hasSingle || hasEP || !hasAlbum {
			t.Errorf("v%d:单曲 / EP 的空结论该丢、普通专辑的留着:single=%v ep=%v album=%v", version, hasSingle, hasEP, hasAlbum)
		}
		if version == 3 && (appleStorefrontTitleCache[found] != "ライラック" || appleStorefrontTitleLegacy["old|legacy|x"] != "旧") {
			t.Errorf("v3:查到的曲名和 Legacy 原样:%v %v", appleStorefrontTitleCache, appleStorefrontTitleLegacy)
		}
		saveAppleStorefrontTitleCache()
		var f appleStorefrontTitleFile
		raw, _ := os.ReadFile(path)
		if json.Unmarshal(raw, &f) != nil || f.Version != appleStorefrontTitleCacheVersion {
			t.Errorf("v%d:存盘该写成当前版本:%s", version, raw)
		}
		appleStorefrontTitleCache, appleStorefrontTitleLegacy, appleStorefrontTitlePath, appleStorefrontTitleDirty = savedCache, savedLegacy, savedPath, savedDirty
	}
}
