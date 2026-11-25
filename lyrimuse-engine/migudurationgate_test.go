package main

import (
	"encoding/json"
	"math"
	"net/http"
	"os"
	"strings"
	"testing"
)

// miguTestdata 读 testdata/migu/ 下一份裁过的真实应答。
func miguTestdata(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile("testdata/migu/" + name)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// miguTestItems 把 testdata/migu/ 下的搜索应答解析成条目。
func miguTestItems(t *testing.T, name string) []miguSearchItem {
	t.Helper()
	var out struct {
		SongResultData struct {
			Result []miguSearchItem `json:"result"`
		} `json:"songResultData"`
	}
	if err := json.Unmarshal([]byte(miguTestdata(t, name)), &out); err != nil {
		t.Fatal(err)
	}
	return out.SongResultData.Result
}

// George Ezra《Shotgun》(真实应答第 5 条,专辑对上):PQ / HQ / LQ 三档估出 63.2 / 80.7 / 201.4 秒,互相对不上,当不知道,
// 时长闸不下结论;只看 PQ 时是 63.2 秒,会被闸掉。各档一致的 Barcelona 照常估出来。
func TestMiguShotgunTierMismatchIsUnknown(t *testing.T) {
	items := miguTestItems(t, "search-shotgun.json")
	shotgun, barcelona := items[5], items[4]
	if shotgun.Name != "Shotgun" || barcelona.Name != "Barcelona" {
		t.Fatalf("testdata 变了: %q %q", shotgun.Name, barcelona.Name)
	}
	if d := shotgun.durationSecs(); d != 0 {
		t.Errorf("Shotgun 各档对不上应当不知道,got %.1f", d)
	}
	if d := barcelona.durationSecs(); math.Abs(d-189.3) > 0.1 {
		t.Errorf("Barcelona 各档一致,got %.1f", d)
	}
	if got := miguCandidateScore(shotgun, "George Ezra", "Shotgun", "Staying at Tamara's", 201.3); got < 0 {
		t.Errorf("时长不知道时不该被时长闸拦下,got %d", got)
	}
	for i := 0; i < 4; i++ {
		if got := miguCandidateScore(items[i], "George Ezra", "Shotgun", "Staying at Tamara's", 201.3); got >= 0 {
			t.Errorf("第 %d 条 %q 是另一个版本,不该收", i, items[i].Name)
		}
	}
}

// 估出的时长跟本地差超 12%(sourceDurationFits)不收:200 秒的条目对本地 227.2 秒(差 11.97%)收、227.6 秒(12.1%)不收,
// 本地短的一边同理;哪边不知道时长都不下结论。
func TestMiguCandidateScoreDurationGate(t *testing.T) {
	it := miguItemFromJSON(t, `{"name":"稻香","lyricUrl":"https://d.musicapp.migu.cn/x","singers":[{"name":"周杰伦"}],`+
		`"newRateFormats":[{"format":"020007","size":"3200000","fileType":"mp3"},{"format":"020010","size":"8000000","fileType":"mp3"}]}`)
	if d := it.durationSecs(); d != 200 {
		t.Fatalf("durationSecs = %v", d)
	}
	for _, c := range []struct {
		local float64
		want  bool
	}{{227.2, true}, {227.6, false}, {176.1, true}, {175.9, false}, {0, true}} {
		if got := miguCandidateScore(it, "周杰伦", "稻香", "", c.local) >= 0; got != c.want {
			t.Errorf("本地 %.1f 秒: 收=%v want %v", c.local, got, c.want)
		}
	}
	unknown := miguItemFromJSON(t, `{"name":"稻香","lyricUrl":"https://d.musicapp.migu.cn/x","singers":[{"name":"周杰伦"}]}`)
	if miguCandidateScore(unknown, "周杰伦", "稻香", "", 400) < 0 {
		t.Error("条目不知道时长时不下结论")
	}
}

// miguFakeHits:假服务器上路径含 part 的请求一共几次。
func miguFakeHits(f *kgFake, part string) int {
	f.mu.Lock()
	defer f.mu.Unlock()
	n := 0
	for target, c := range f.hits {
		if strings.Contains(target, part) {
			n += c
		}
	}
	return n
}

// Yves Larock《Rise Up》本地 455.4 秒:真实应答前 8 条没有一条对得上(Original Mix 371 秒),两种搜法都挑不出,一份歌词都不取。
func TestResolveMiguNoPickWhenNoneFits(t *testing.T) {
	resetSourceCachesForTest(t)
	search := miguTestdata(t, "search-riseup.json")
	f := withKugouFake(t, func(target string) (int, string) {
		if strings.HasSuffix(target, "/content/search_all.do") {
			return http.StatusOK, search
		}
		return http.StatusOK, miguFakeLRC
	})
	if r := resolveMiguLyric(qqRoundCtx(), "Yves Larock", "Rise Up (feat. Jaba)", "Rise Up", 455.4); r.lyrics != "" || r.title != "" {
		t.Fatalf("没有对得上的,不该交: %+v", r)
	}
	if n := miguFakeHits(f, "/data/oss/"); n != 0 {
		t.Errorf("不该取任何一份歌词,取了 %d 次", n)
	}
	// 时长不知道时照旧挑得出来(时长闸不下结论)。
	resetSourceCachesForTest(t)
	if r := resolveMiguLyric(qqRoundCtx(), "Yves Larock", "Rise Up (feat. Jaba)", "Rise Up", 0); r.lyrics == "" {
		t.Fatal("不知道时长时应照旧挑得出来")
	}
}

// 纯文本那条路同样过时长闸:George Benson《Being With You》本地 234.8 秒,只剩 189.8 秒的「remastered Lp Version」时不交
// 它的纯文本;235.1 秒那条在时照常取它。
func TestResolveMiguPlainTextObeysDurationGate(t *testing.T) {
	items := miguTestItems(t, "search-benson.json")
	const plain = "@migu music@\nline one\nline two\nline three\n"
	for _, c := range []struct {
		name      string
		items     []miguSearchItem
		wantTitle string
	}{
		{"只剩另一剪辑", items[1:2], ""},
		{"有对得上的那条", items, "Being With You"},
	} {
		t.Run(c.name, func(t *testing.T) {
			resetSourceCachesForTest(t)
			b, _ := json.Marshal(map[string]any{"code": "000000", "songResultData": map[string]any{"result": c.items}})
			withKugouFake(t, func(target string) (int, string) {
				if strings.HasSuffix(target, "/content/search_all.do") {
					return http.StatusOK, string(b)
				}
				return http.StatusOK, plain
			})
			r := resolveMiguLyric(qqRoundCtx(), "George Benson", "Being With You", "The Ultimate Collection", 234.8)
			if r.title != c.wantTitle || (r.lyrics != "") != (c.wantTitle != "") {
				t.Fatalf("title=%q lyrics=%q", r.title, r.lyrics)
			}
		})
	}
}
