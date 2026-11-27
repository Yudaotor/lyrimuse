package main

import (
	"encoding/base64"
	"encoding/xml"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"
)

// PetitLyrics 审查的几条:只按歌名搜回来的三角兜底要专辑逐字相同、语种缩写算版本、歌手为空不问、时长闸加 12%、查无缓存 30 分钟、
// 被拒与接口变形报失败原因、逐字里的标点不单独占时间。testdata/petitlyrics 下是真实应答(上传者名和 id 已换掉)。见 09 章决策 477。

func petitTestdata(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", "petitlyrics", name))
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// petitTestdataSongs:一份真实应答里的全部曲目。
func petitTestdataSongs(t *testing.T, name string) []petitSong {
	t.Helper()
	var out petitResponse
	if err := xml.Unmarshal([]byte(petitTestdata(t, name)), &out); err != nil {
		t.Fatal(err)
	}
	return out.Songs
}

// withPetitCaches:进程内缓存换成空的,测完换回。
func withPetitCaches(t *testing.T) {
	t.Helper()
	petitMu.Lock()
	saved := petitCache
	petitCache = newLyricResultCache[petitResult]()
	petitMu.Unlock()
	t.Cleanup(func() {
		petitMu.Lock()
		petitCache = saved
		petitMu.Unlock()
	})
}

// Sech & Omar Courtz《Baby》:带歌手搜一条不回,只按歌名带着时长搜回 20 条同长的 Baby,Tasty 那条(专辑《Weep / Baby - Single》
// 包含本地专辑名、时长差 0.6%)原来靠三角放行、交了英文的词。现在只按歌名搜回来的要专辑逐字相同,这一轮什么都不交、也不去取词。
func TestPetitTitleOnlyTriangleNeedsExactAlbum(t *testing.T) {
	withPetitCaches(t)
	var fetched []string
	withPetitFake(t, func(r *http.Request, target string) (int, string) {
		_ = r.ParseForm()
		if id := r.Form.Get("key_lyricsId"); id != "" {
			fetched = append(fetched, id)
			return http.StatusOK, petitTestdata(t, "lyrics-3012435-tasty-baby.xml")
		}
		if r.Form.Get("key_artist") != "" {
			return http.StatusOK, petitTestdata(t, "search-baby-sech.xml")
		}
		return http.StatusOK, petitTestdata(t, "search-baby-title-only.xml")
	})
	const artist, title, album, dur = "Sech & Omar Courtz", "Baby", "Baby - Single", 201.29
	if r := petitLyric(qqRoundCtx(), artist, title, album, dur); r.lyrics != "" || r.artist != "" {
		t.Errorf("同长的同名单曲不能靠三角混进来: %+v", r)
	}
	if len(fetched) != 0 {
		t.Errorf("一条都没过闸,不该去取词: %v", fetched)
	}

	var tasty petitSong
	for _, s := range petitTestdataSongs(t, "search-baby-title-only.xml") {
		if s.LyricsID == "3012435" {
			tasty = s
		}
		if sc := petitCandidateScore(s, artist, title, album, dur, false); sc >= 0 {
			t.Errorf("只按歌名搜回来的 %s / %s / %s 不该过闸(%d)", s.Title, s.Artist, s.Album, sc)
		}
	}
	if tasty.LyricsID == "" {
		t.Fatal("前提:应答里有 Tasty 那条")
	}
	if !lyricRecordingTriangleMatchesGuarded(tasty.Title, tasty.Album, tasty.Artist, tasty.durationSecs(), title, album, artist, dur) {
		t.Fatal("前提:三角本身放行它")
	}
	if petitCandidateScore(tasty, artist, title, album, dur, true) < 0 {
		t.Error("带着歌手搜回来的照旧可以靠三角收下")
	}
	if petitCandidateScore(tasty, artist, title, "Weep / Baby - Single", dur, false) < 0 {
		t.Error("只按歌名搜回来、专辑逐字相同的照旧可以靠三角收下")
	}
	if petitCandidateScore(tasty, artist, title, "WEEP / BABY - SINGLE", dur, false) < 0 {
		t.Error("专辑只差大小写算逐字相同")
	}
}

// TAEYANG《Ringa Linga》(韩文原版,专辑《Rise》):别名轮按 SOL 搜回来的《RINGA LINGA (JPN Ver.)》是日文版,现在按语种版本拦下;
// 不带标记的那条(《THE BEST OF BIGBANG 2006-2014》)照常收。本地就是日文版时 JPN Ver. 照收。
func TestPetitLanguageAbbrevVersionRejected(t *testing.T) {
	songs := petitTestdataSongs(t, "search-ringa-linga-sol.xml")
	const artist, title, album, dur = "SOL (from BIGBANG)", "Ringa Linga", "Rise", 227.0
	jpn, plain := 0, 0
	for _, s := range songs {
		sc := petitCandidateScore(s, artist, title, album, dur, true)
		switch {
		case strings.Contains(s.Title, "JPN Ver."):
			jpn++
			if sc >= 0 {
				t.Errorf("%s(%s)是日文版,不该收: %d", s.Title, s.LyricsID, sc)
			}
			if petitCandidateScore(s, "SOL", "RINGA LINGA (JPN Ver.)", "RISE", s.durationSecs(), true) < 0 {
				t.Errorf("本地也是 JPN Ver. 时照收: %s", s.LyricsID)
			}
		case s.Title == "RINGA LINGA":
			plain++
			if sc < 0 {
				t.Errorf("不带标记的 %s(%s)照常收", s.Title, s.LyricsID)
			}
		}
	}
	if jpn != 3 || plain != 2 {
		t.Fatalf("前提:应答里 3 条 JPN Ver.、2 条不带标记,实际 %d / %d", jpn, plain)
	}
}

// 歌手为空(空白也算)一个请求都不发。
func TestPetitEmptyArtistNoRequest(t *testing.T) {
	withPetitCaches(t)
	n := 0
	withPetitFake(t, func(*http.Request, string) (int, string) {
		n++
		return http.StatusOK, petitTestResponse(petitTestSong("1", "Song", "Someone", "Song", 200000, "3", "1", petitTestSync))
	})
	for _, artist := range []string{"", "  "} {
		if r := petitLyric(qqRoundCtx(), artist, "Song", "Song", 200); r.lyrics != "" {
			t.Errorf("歌手 %q:不该交词 %+v", artist, r)
		}
	}
	if n != 0 {
		t.Errorf("歌手为空不发请求,实际 %d 个", n)
	}
}

// 时长闸:差过 12%(sourceDurationFits)或差过 8 秒都不收,两道都要过。
func TestPetitDurationGate(t *testing.T) {
	score := func(local, cand float64) int {
		s := petitSong{LyricsID: "1", Title: "Song", Artist: "Someone", Album: "Song", Duration: fmt.Sprint(int(cand * 1000)), LyricsType: "3"}
		return petitCandidateScore(s, "Someone", "Song", "Song", local, true)
	}
	for _, c := range []struct {
		local, cand float64
		ok          bool
		why         string
	}{
		{30, 36, false, "短曲差 6 秒(17%)过不了 12%"},
		{30, 33, true, "短曲差 3 秒(9%)"},
		{60, 66, true, "差 6 秒(9%)"},
		{300, 309, false, "差 9 秒(3%)过不了 8 秒"},
		{300, 307, true, "差 7 秒(2%)"},
		{0, 36, true, "本地不知道时长不比"},
	} {
		if got := score(c.local, c.cand) >= 0; got != c.ok {
			t.Errorf("%s:本地 %.0f 秒、候选 %.0f 秒,收=%v", c.why, c.local, c.cand, got)
		}
	}
}

func TestPetitCacheKeyDurationKnown(t *testing.T) {
	if a, b := petitCacheKey("A", "T", "Al", 200), petitCacheKey("A", "T", "Al", 0); a == b || a != "A|T|Al|1" || b != "A|T|Al|0" {
		t.Errorf("时长知不知道分两个键: %q / %q", a, b)
	}
	if petitCacheKey("A", "T", "Al", 200) != petitCacheKey("A", "T", "Al", 231) {
		t.Error("具体秒数不进键(由 sameAskedDuration 管)")
	}
}

// 请求都问成了、没拿到词的结论缓存 30 分钟;时长抖动以内命中,换时长、不知道时长、过期重问;没问成的不进,有词的进的是另一份缓存。
func TestPetitNoneCache(t *testing.T) {
	now := withTTLCacheClock(t)
	withPetitCaches(t)
	n := 0
	mode := "none"
	withPetitFake(t, func(r *http.Request, target string) (int, string) {
		n++
		_ = r.ParseForm()
		switch mode {
		case "502":
			return http.StatusBadGateway, ""
		case "fetch502":
			if r.Form.Get("key_lyricsId") != "" {
				return http.StatusBadGateway, ""
			}
			return http.StatusOK, petitTestResponse(petitTestSong("2", "Song", "Someone", "Song", 200000, "3", "1", ""))
		case "unparsable":
			if r.Form.Get("key_lyricsId") != "" {
				return http.StatusOK, petitTestResponse(petitTestSong("2", "Song", "Someone", "Song", 200000, "3", "1", "not base64!"))
			}
			return http.StatusOK, petitTestResponse(petitTestSong("2", "Song", "Someone", "Song", 200000, "3", "1", ""))
		case "hit":
			return http.StatusOK, petitTestResponse(petitTestSong("1", "Song", "Someone", "Song", 200000, "3", "1", petitTestSync))
		}
		return http.StatusOK, petitTestdata(t, "search-none.xml")
	})
	ask := func(dur float64) petitResult { return petitLyric(qqRoundCtx(), "Someone", "Song", "Song", dur) }
	steps := []struct {
		name  string
		dur   float64
		after time.Duration
		want  int
	}{
		{"第一次:带歌手、只按歌名各搜一次", 200, 0, 2},
		{"再问:命中", 200, 0, 0},
		{"时长抖动 1.5 秒以内:命中", 201.5, 0, 0},
		{"29 分钟后:还命中", 200, 29 * time.Minute, 0},
		{"再过 2 分钟过期:重问", 200, 2 * time.Minute, 2},
		{"换了时长:重问", 210, 0, 2},
		{"不知道时长:另一个键", 0, 0, 2},
		{"知道时长的那份不受影响", 210, 0, 0},
	}
	for _, s := range steps {
		*now = now.Add(s.after)
		before := n
		if r := ask(s.dur); r.lyrics != "" {
			t.Fatalf("%s:不该有词 %+v", s.name, r)
		}
		if got := n - before; got != s.want {
			t.Errorf("%s:发了 %d 个请求,该是 %d", s.name, got, s.want)
		}
	}
	if petitNoneCache.len() == 0 {
		t.Fatal("查无的结论该进缓存")
	}

	for _, m := range []string{"502", "fetch502"} {
		petitNoneCache.reset()
		mode = m
		before := n
		ask(200)
		first := n - before
		ask(200)
		if got := n - before - first; first == 0 || got == 0 {
			t.Errorf("%s:没问成的不进缓存,第二次照问,两次各 %d / %d 个", m, first, got)
		}
	}

	petitNoneCache.reset()
	mode = "unparsable"
	ask(200)
	before := n
	ask(200)
	if n != before {
		t.Error("取到的逐字解不开也是问成了、没拿到词,进查无缓存")
	}

	petitNoneCache.reset()
	mode = "hit"
	if r := ask(200); r.lyrics == "" {
		t.Fatal("该取到词")
	}
	if petitNoneCache.len() != 0 {
		t.Error("有词的不进查无缓存")
	}
}

// 401 / 403 / 451 和别的错误码报 petitlyrics_rejected(补查轮不再问它)、算没问成、记进接口熔断;正常答了(含查无)清掉;5xx、429 不报。
func TestPetitRejectedReportsFailure(t *testing.T) {
	p := petitProvider{}
	withPetitCaches(t)
	for _, c := range []struct {
		name   string
		status int
		body   string
	}{
		{"401", http.StatusUnauthorized, ""},
		{"403", http.StatusForbidden, ""},
		{"451", http.StatusUnavailableForLegalReasons, ""},
		{"参数错", http.StatusOK, `<response><status>8150f001</status></response>`},
	} {
		n := 0
		withPetitFake(t, func(*http.Request, string) (int, string) {
			n++
			return c.status, c.body
		})
		petitLyric(qqRoundCtx(), "Someone", "Song", "Song", 200)
		if p.DiagnosedFailure() != lyricFailureReasonPetitLyricsRejected || p.QueryIndependentFailure() != lyricFailureReasonPetitLyricsRejected {
			t.Errorf("%s:应报 petitlyrics_rejected,实际 %q / %q", c.name, p.DiagnosedFailure(), p.QueryIndependentFailure())
		}
		if n != 1 {
			t.Errorf("%s:被拒不换客户端、不再搜下一组,实际 %d 个请求", c.name, n)
		}
		if petitNoneCache.len() != 0 {
			t.Errorf("%s:被拒算没问成,不进查无缓存", c.name)
		}
		withPetitFake(t, func(*http.Request, string) (int, string) { return http.StatusOK, petitTestdata(t, "search-none.xml") })
		petitSetLastFailure(lyricFailureReasonPetitLyricsRejected)
		petitLyric(qqRoundCtx(), "Someone", "Song", "Song", 200)
		if p.DiagnosedFailure() != "" {
			t.Errorf("%s 之后正常答了(查无)该清掉,实际 %q", c.name, p.DiagnosedFailure())
		}
		petitNoneCache.reset()
	}

	for _, status := range []int{http.StatusBadGateway, http.StatusTooManyRequests} {
		withPetitFake(t, func(*http.Request, string) (int, string) { return status, "" })
		petitLyric(qqRoundCtx(), "Someone", "Song", "Song", 200)
		if p.DiagnosedFailure() != "" {
			t.Errorf("%d 不算拒绝,实际 %q", status, p.DiagnosedFailure())
		}
	}

	// 200 却是空应答体:网关整体拒收,报 petitlyrics_rejected,不换客户端。
	n := 0
	withPetitFake(t, func(*http.Request, string) (int, string) {
		n++
		return http.StatusOK, " "
	})
	petitLyric(qqRoundCtx(), "Someone", "Empty", "Song", 200)
	if p.DiagnosedFailure() != lyricFailureReasonPetitLyricsRejected || n != 1 || petitClientIdx.Load() != 0 {
		t.Errorf("空应答体:报 petitlyrics_rejected、不换客户端,实际 %q、%d 个请求、第 %d 组", p.DiagnosedFailure(), n, petitClientIdx.Load())
	}

	// 同一台主机连着被拒 endpointTripAfter 次之后停发;中间正常答了一次就从头数。
	rejecting := true
	f := withPetitFake(t, func(*http.Request, string) (int, string) {
		if rejecting {
			return http.StatusForbidden, ""
		}
		return http.StatusOK, petitTestdata(t, "search-none.xml")
	})
	const target = "https://p1.petitlyrics.com/api/GetPetitLyricsData.php"
	for i := range endpointTripAfter - 1 {
		petitLyric(qqRoundCtx(), "Someone", fmt.Sprint("Before ", i), "", 200)
	}
	rejecting = false
	petitLyric(qqRoundCtx(), "Someone", "Accepted", "", 200)
	rejecting = true
	for i := range endpointTripAfter - 1 {
		petitLyric(qqRoundCtx(), "Someone", fmt.Sprint("After ", i), "", 200)
	}
	if sent, want := f.count(target), 2*(endpointTripAfter-1)+2; sent != want {
		t.Errorf("中间正常答了一次就从头数,一直没停发:该发 %d 次,实际 %d", want, sent)
	}
	for i := range 3 {
		petitLyric(qqRoundCtx(), "Someone", fmt.Sprint("Trip ", i), "", 200)
	}
	if sent, want := f.count(target), 2*(endpointTripAfter-1)+2+1; sent != want {
		t.Errorf("连着被拒 %d 次后该停发:该发 %d 次,实际 %d", endpointTripAfter, want, sent)
	}
}

// 三组编号在同一次请求里都被作废、应答解不开、没有 status:报 petitlyrics_endpoint_changed,补查轮不再问它;只作废一组、换下一组
// 答上了不报;正常答了清掉。编号被作废记进那台主机的接口熔断:每轮都三组全被作废时,几轮之后一个请求都不发。
func TestPetitEndpointChanged(t *testing.T) {
	p := petitProvider{}
	withPetitCaches(t)
	revoked := `<response><status>` + petitStatusUnknownClient + `</status></response>`
	for _, c := range []struct {
		name string
		body func(target string) string
	}{
		{"三组都作废", func(string) string { return revoked }},
		{"回 HTML", func(string) string { return "<html><body><p>maintenance</body></html>" }},
		{"回 JSON", func(string) string { return `{"status":"ok"}` }},
		{"没有 status", func(string) string { return `<response><songs></songs></response>` }},
	} {
		withPetitFake(t, func(_ *http.Request, target string) (int, string) { return http.StatusOK, c.body(target) })
		petitLyric(qqRoundCtx(), "Someone", "Song", "Song", 200)
		if p.DiagnosedFailure() != lyricFailureReasonPetitLyricsEndpointChanged || p.QueryIndependentFailure() != lyricFailureReasonPetitLyricsEndpointChanged {
			t.Errorf("%s:应报 petitlyrics_endpoint_changed,实际 %q / %q", c.name, p.DiagnosedFailure(), p.QueryIndependentFailure())
		}
		if petitNoneCache.len() != 0 {
			t.Errorf("%s:没问成,不进查无缓存", c.name)
		}
	}

	withPetitFake(t, func(_ *http.Request, target string) (int, string) {
		if strings.Contains(target, "p1.") {
			return http.StatusOK, revoked
		}
		return http.StatusOK, petitTestdata(t, "search-none.xml")
	})
	petitLyric(qqRoundCtx(), "Someone", "Song 2", "Song", 200)
	if p.DiagnosedFailure() != "" {
		t.Errorf("只作废一组、下一组答上了:不报,实际 %q", p.DiagnosedFailure())
	}

	withPetitFake(t, func(_ *http.Request, target string) (int, string) {
		if strings.Contains(target, "p1.") {
			return http.StatusOK, revoked
		}
		return http.StatusBadGateway, ""
	})
	petitLyric(qqRoundCtx(), "Someone", "Song 4", "Song", 200)
	if p.DiagnosedFailure() != "" {
		t.Errorf("只作废一组、另两组 5xx:不报,实际 %q", p.DiagnosedFailure())
	}

	petitSetLastFailure(lyricFailureReasonPetitLyricsEndpointChanged)
	withPetitFake(t, func(*http.Request, string) (int, string) { return http.StatusOK, petitTestdata(t, "search-none.xml") })
	petitLyric(qqRoundCtx(), "Someone", "Song 3", "Song", 200)
	if p.DiagnosedFailure() != "" {
		t.Errorf("正常答了清掉,实际 %q", p.DiagnosedFailure())
	}

	n := 0
	withPetitFake(t, func(*http.Request, string) (int, string) {
		n++
		return http.StatusOK, revoked
	})
	for i := range endpointTripAfter + 2 {
		petitLyric(qqRoundCtx(), "Someone", fmt.Sprint("Revoked ", i), "", 200)
	}
	before := n
	petitLyric(qqRoundCtx(), "Someone", "Revoked last", "", 200)
	if n != before || n != len(petitClients)*endpointTripAfter {
		t.Errorf("每台主机连着被作废 %d 次后停发:一共该发 %d 个、之后 0 个,实际 %d、之后 %d", endpointTripAfter,
			len(petitClients)*endpointTripAfter, before, n-before)
	}
}

// 标点不单独占一段时间:开括号、前引号并进后一个字,别的并进前一个字;一行开头的、没处并的照旧。文字次序不变。
func TestPetitMergePunct(t *testing.T) {
	data := petitTestWSY(
		append(append(petitChars(1000, 100, "Woah"), petitTestWord{1400, 1767, ","}, petitTestWord{1767, 1800, " "}),
			petitChars(2000, 100, "yeah")...),
		append(append(petitChars(5000, 100, "me"), petitTestWord{5200, 5250, "("}), append(petitChars(5300, 100, "ok"),
			petitTestWord{5500, 5600, ")"}, petitTestWord{5600, 5650, "…"})...),
		[]petitTestWord{{8000, 8100, "「"}, {8100, 8200, "君"}, {8200, 8300, "」"}, {8300, 8400, "、"}, {8400, 8500, "と"}},
		[]petitTestWord{{9000, 9100, "~"}, {9100, 9200, "あ"}, {9200, 9300, "("}},
		[]petitTestWord{{10000, 10100, "a"}, {10100, 10150, " "}, {10200, 10300, "“"}, {10300, 10400, "b"}, {10400, 10500, "♪"},
			{10500, 10600, "("}, {10600, 10700, "「"}, {10700, 10800, "c"}},
		[]petitTestWord{{11000, 11100, "l"}, {11100, 11200, ","}, {11200, 11300, " "}, {11300, 11400, "\""}, {11400, 11500, "H"}},
	)
	lrc, yrc := petitBuildLyrics(data)
	if want := "[00:01.00]Woah, yeah\n[00:05.00]me(ok)…\n[00:08.00]「君」、と\n[00:09.00]~あ(\n[00:10.00]a “b♪(「c\n[00:11.00]l, \"H\n"; lrc != want {
		t.Errorf("LRC 不变:\n%s\n期望:\n%s", lrc, want)
	}
	want := []string{
		"[1000,1400](1000,800,0)Woah, (2000,400,0)yeah",
		"[5000,650](5000,200,0)me(5200,450,0)(ok)…",
		"[8000,500](8000,400,0)「君」、(8400,100,0)と",
		"[9000,300](9000,100,0)~(9100,200,0)あ(",
		"[10000,800](10000,150,0)a (10200,300,0)“b♪(10500,300,0)(「c",
		"[11000,500](11000,300,0)l, (11300,200,0)\"H",
	}
	if got := strings.Split(yrc, "\n"); strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Errorf("YRC:\n%s\n期望:\n%s", yrc, strings.Join(want, "\n"))
	}
}

// 真实逐字(Tasty《Baby》,一份里有开括号、闭括号):解完没有只有标点的字,每行的字拼起来跟 LRC 那一行一样。
func TestPetitMergePunctRealLyrics(t *testing.T) {
	songs := petitTestdataSongs(t, "lyrics-3012435-tasty-baby.xml")
	if len(songs) != 1 || songs[0].LyricsType != petitTypeWord {
		t.Fatalf("前提:一份逐字 %+v", songs)
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(songs[0].LyricsData))
	if err != nil || !strings.Contains(string(raw), "<wordstring>(</wordstring>") {
		t.Fatalf("前提:原始逐字里有单独的括号 %v", err)
	}
	lrc, yrc := petitBuildLyrics(songs[0].LyricsData)
	lrcLines := map[string]bool{}
	for _, l := range strings.Split(strings.TrimSpace(lrc), "\n") {
		lrcLines[strings.TrimSpace(l[strings.Index(l, "]")+1:])] = true
	}
	stamp := regexp.MustCompile(`\(\d+,\d+,0\)`)
	tokens := 0
	for _, line := range strings.Split(yrc, "\n") {
		var text strings.Builder
		for _, tok := range stamp.Split(line, -1)[1:] {
			tokens++
			if petitPunctOnly(strings.TrimSpace(tok)) {
				t.Errorf("只有标点的字还单独占时间: %q in %q", tok, line)
			}
			text.WriteString(tok)
		}
		if !lrcLines[strings.TrimSpace(text.String())] {
			t.Errorf("字拼起来跟 LRC 对不上: %q", text.String())
		}
	}
	if tokens < 50 {
		t.Fatalf("前提:解出一整份逐字,实际 %d 个字", tokens)
	}
}
