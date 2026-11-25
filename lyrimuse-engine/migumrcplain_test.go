package main

import (
	"net/http"
	"strings"
	"testing"
)

// miguFileFake:search_all.do 答 search,路径结尾对上 files 里的键就答那份,别的 404。
func miguFileFake(t *testing.T, search string, files map[string]string) *kgFake {
	t.Helper()
	return withKugouFake(t, func(target string) (int, string) {
		if strings.HasSuffix(target, "/content/search_all.do") {
			return http.StatusOK, search
		}
		for suffix, body := range files {
			if strings.HasSuffix(target, suffix) {
				return http.StatusOK, body
			}
		}
		return http.StatusNotFound, ""
	})
}

// 真实应答:宋冬野《安和桥》那条 LRC 只有纯文本,MRC 解得开。按名次轮到它时拉 MRC,从逐字压出整行歌词,两份一起交,不再是纯文本。
// Michael Jackson《Hold My Hand》同理。
func TestResolveMiguUsesMRCWhenLRCIsPlain(t *testing.T) {
	for _, c := range []struct {
		name, search, lrcPath, mrcPath, lrc, mrc string
		artist, title, album                     string
		dur                                      float64
		wantLines                                int
		first, last                              string // 第一句真歌词(38 秒起,前面是一行编曲署名)、最后一句
	}{
		{"安和桥", "search-anheqiao.json", "/62/zn/bbe58482b3134f7ab3893312e2d3680f", "/5u/82/50d40d068beb4c92a9a40ba3afbd8c5a",
			"anheqiao.lrc", "anheqiao.mrc", "宋冬野", "安和桥", "安和桥北", 251.1, 27, "让我再看你一遍从南到北", "所以你好再见"},
		{"Hold My Hand", "search-holdmyhand.json", "/62/zw/0f8c487b88ea439788bc9ec12c9f4baa", "/48/s3/15130075b5d949e58fd3ded6ab487416",
			"holdmyhand.lrc", "holdmyhand.mrc", "Michael Jackson & Akon", "Hold My Hand", "Michael", 213.5, 53, "", ""},
	} {
		t.Run(c.name, func(t *testing.T) {
			resetSourceCachesForTest(t)
			f := miguFileFake(t, miguTestdata(t, c.search), map[string]string{
				c.lrcPath: miguTestdata(t, c.lrc), c.mrcPath: miguTestdata(t, c.mrc)})
			r := resolveMiguLyric(qqRoundCtx(), c.artist, c.title, c.album, c.dur)
			if r.plainOnly || !isTimedLRC(r.lyrics) || r.yrc == "" {
				t.Fatalf("该交带时间轴的整行和逐字: plainOnly=%v lyrics=%.120q yrc=%d 字节", r.plainOnly, r.lyrics, len(r.yrc))
			}
			lines := strings.Split(strings.TrimSpace(r.lyrics), "\n")
			if len(lines) != c.wantLines || len(strings.Split(strings.TrimSpace(r.yrc), "\n")) != c.wantLines {
				t.Errorf("整行 %d 行、逐字 %d 行,want %d", len(lines), len(strings.Split(strings.TrimSpace(r.yrc), "\n")), c.wantLines)
			}
			if c.first != "" && (!strings.Contains(r.lyrics, "[00:38.") || !strings.Contains(r.lyrics, c.first) || !strings.HasSuffix(lines[len(lines)-1], c.last)) {
				t.Errorf("该从 38 秒「%s」唱到「%s」: %.200q", c.first, c.last, r.lyrics)
			}
			if usableYRC(r.lyrics, r.yrc) == "" {
				t.Error("逐字跟压出来的整行该对得上")
			}
			if n := f.count("https://d.musicapp.migu.cn/data/oss/resource/00" + c.mrcPath); n != 1 {
				t.Errorf("MRC 该只拉一次,拉了 %d 次", n)
			}
		})
	}
}

// 第 1 名只有纯文本:带 mrcurl 且解得开时它排在第 2 名带时间轴的 LRC 前面;MRC 没取到、解不开、解出来不到三行带时间轴的时退到
// 第 2 名;第 2 名也没有时交第 1 名的纯文本。
func TestResolveMiguMRCRankOrder(t *testing.T) {
	const plain = "@migu music@\nline one\nline two\nline three\n"
	search := miguParitySearch(
		`{"name":"稻香","singers":[{"name":"周杰伦"}],"lyricUrl":"https://d.musicapp.migu.cn/l/p.lrc","mrcurl":"https://d.musicapp.migu.cn/l/p.mrc"}`,
		`{"name":"稻香","singers":[{"name":"周杰伦"}],"lyricUrl":"https://d.musicapp.migu.cn/l/2.lrc"}`)
	for _, c := range []struct {
		name, mrc, second  string
		wantLyrics         string
		wantYRC, wantPlain bool
	}{
		{"MRC 解得开:第 1 名", miguTestdata(t, "anheqiao.mrc"), miguFakeLRC, "", true, false},
		{"MRC 只解出两行:第 2 名", miguMRCFixtureHex, miguFakeLRC, miguFakeLRC, false, false},
		{"MRC 没取到:第 2 名", "", miguFakeLRC, miguFakeLRC, false, false},
		{"MRC 解不开:第 2 名", "0123456789abcdef0123456789abcdef", miguFakeLRC, miguFakeLRC, false, false},
		{"都没有:第 1 名的纯文本", "", "", "line one\nline two\nline three", false, true},
	} {
		t.Run(c.name, func(t *testing.T) {
			resetSourceCachesForTest(t)
			files := map[string]string{"/l/p.lrc": plain}
			if c.mrc != "" {
				files["/l/p.mrc"] = c.mrc
			}
			if c.second != "" {
				files["/l/2.lrc"] = c.second
			}
			miguFileFake(t, search, files)
			r := resolveMiguLyric(qqRoundCtx(), "周杰伦", "稻香", "", 0)
			if c.wantLyrics != "" && r.lyrics != c.wantLyrics {
				t.Errorf("lyrics=%q want %q", r.lyrics, c.wantLyrics)
			}
			if (r.yrc != "") != c.wantYRC || r.plainOnly != c.wantPlain {
				t.Errorf("yrc=%q plainOnly=%v", r.yrc, r.plainOnly)
			}
			if c.wantYRC && (!isTimedLRC(r.lyrics) || !strings.Contains(r.lyrics, "让我再看你一遍从南到北")) {
				t.Errorf("整行该从逐字压出来: %q", r.lyrics)
			}
		})
	}
}

// 纯文本经 untimedLyricsText 整理:行首的时间戳、标签行、署名行去掉;「暂无歌词」、不到三行正文的不交;纯音乐占位
// (真实文件「[00:00.00]此歌曲为纯音乐，请欣赏」)不交正文、说纯音乐,带上匹配到的那条的歌名、歌手、时长,不为它问专辑封面。
func TestResolveMiguPlainTextCleanup(t *testing.T) {
	search := miguParitySearch(`{"name":"Alma Mia","singers":[{"name":"Hermanos Gutierrez"}],"albums":[{"id":"7","name":"Los Ojos Del Cóndor"}],` +
		`"lyricUrl":"https://d.musicapp.migu.cn/l/1.lrc","newRateFormats":` + miguRateFormatsJSON("3120694") + `}`)
	for _, c := range []struct {
		name, lrc, want string
		instrumental    bool
	}{
		{"行首时间戳和署名", "[00:00.00]Out in the city\n作词：A\nline two\n[ti:Alma Mia]\nline three\n", "Out in the city\nline two\nline three", false},
		{"暂无歌词", "[00:00.00]暂无歌词\n", "", false},
		{"不到三行", "@migu music@\nline one\nline two\n", "", false},
		{"纯音乐占位", miguTestdata(t, "hermanos-placeholder.lrc"), "", true},
	} {
		t.Run(c.name, func(t *testing.T) {
			resetSourceCachesForTest(t)
			f := miguFileFake(t, search, map[string]string{"/l/1.lrc": c.lrc})
			r := resolveMiguLyric(qqRoundCtx(), "Hermanos Gutierrez", "Alma Mia", "Los Ojos Del Cóndor", 195)
			if r.lyrics != c.want || r.plainOnly != (c.want != "") || r.instrumental != c.instrumental {
				t.Fatalf("lyrics=%q plainOnly=%v instrumental=%v", r.lyrics, r.plainOnly, r.instrumental)
			}
			if c.instrumental {
				if r.title != "Alma Mia" || r.artist != "Hermanos Gutierrez" || r.album != "Los Ojos Del Cóndor" || r.durationSecs < 195 || r.durationSecs > 196 {
					t.Errorf("纯音乐的说法该带上匹配到的那条: %+v", r)
				}
				if n := miguFakeHits(f, miguAlbumInfoPath); n != 0 {
					t.Errorf("纯音乐不用问专辑封面,问了 %d 次", n)
				}
			}
		})
	}
}

// 排序那一层:咪咕说纯音乐时不出候选,搭一条咪咕的纯音乐标记;纯文本排在别家纯文本后面(plainTextLast)。
func TestMiguInstrumentalClaimRanksAsMarker(t *testing.T) {
	raw := map[string]lyricSourceResult{lyricSourceMigu: {source: lyricSourceMigu, instrumental: true, matchTitle: "Alma Mia", matchArtist: "Hermanos Gutierrez", srcDur: 195}}
	scored := rankLyricSourceResults("Hermanos Gutierrez", "Alma Mia", "", 195, raw)
	if len(scored) != 1 || !scored[0].Instrumental || scored[0].Source != lyricSourceMigu || scored[0].Title != "Alma Mia" {
		t.Fatalf("该只有一条咪咕的纯音乐标记: %+v", scored)
	}
	if lyricSourcePlainTextOrder(lyricSourceMigu) != plainTextLast {
		t.Error("咪咕的纯文本排在别家后面")
	}
}

// 接到 LyricProvider 上那一层也把纯音乐的说法交出去(SourceResult.instrumental),带上匹配到的那条。
func TestMiguProviderResolveCarriesInstrumental(t *testing.T) {
	resetSourceCachesForTest(t)
	search := miguParitySearch(`{"name":"Resolve 占位","singers":[{"name":"Lyrimuse测试"}],"lyricUrl":"https://d.musicapp.migu.cn/l/1.lrc"}`)
	miguFileFake(t, search, map[string]string{"/l/1.lrc": "[00:00.00]此歌曲为纯音乐，请欣赏\n"})
	r := miguProvider{}.Resolve(qqRoundCtx(), ProviderQuery{Artist: "Lyrimuse测试", Title: "Resolve 占位", SourceTitle: "Resolve 占位"}, RoundEnv{})
	if !r.instrumental || r.lyr != "" || r.plainOnly || r.matchTitle != "Resolve 占位" || r.matchArtist != "Lyrimuse测试" {
		t.Fatalf("该交纯音乐的说法、不交正文: %+v", r)
	}
}
