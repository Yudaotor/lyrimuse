package main

import (
	"bytes"
	"log"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// testSpotifyAccount:一个账号目录里各份文件的修改时间(离现在几分钟以前,0 = 没有这份文件)。
type testSpotifyAccount struct {
	name                    string
	state, request          int
	dbLog, dbTable, dbDirAt int
}

func testSpotifyAccounts(t *testing.T, accounts ...testSpotifyAccount) string {
	t.Helper()
	root := t.TempDir()
	now := time.Now()
	touch := func(path string, ago int) {
		if ago == 0 {
			return
		}
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
		at := now.Add(-time.Duration(ago) * time.Minute)
		if err := os.Chtimes(path, at, at); err != nil {
			t.Fatal(err)
		}
	}
	for _, a := range accounts {
		dir := filepath.Join(root, a.name)
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		touch(filepath.Join(dir, "context_player_state_restore"), a.state)
		touch(filepath.Join(dir, "list_player_play_request"), a.request)
		db := filepath.Join(dir, "primary.ldb")
		touch(filepath.Join(db, "000002.log"), a.dbLog)
		touch(filepath.Join(db, "000001.ldb"), a.dbTable)
		if a.dbDirAt != 0 {
			// LOG 是 LevelDB 自己的运行日志,不算数据文件。
			touch(filepath.Join(db, "LOG"), a.dbDirAt)
			at := now.Add(-time.Duration(a.dbDirAt) * time.Minute)
			if err := os.Chtimes(db, at, at); err != nil {
				t.Fatal(err)
			}
		}
	}
	old := spotifyISRCUsersDirOverride
	spotifyISRCUsersDirOverride = root
	t.Cleanup(func() { spotifyISRCUsersDirOverride = old })
	return root
}

func TestSpotifyLocateUserDir(t *testing.T) {
	for _, c := range []struct {
		name     string
		accounts []testSpotifyAccount
		want     string
		state    spotifyStateStatus
	}{
		{"只有新文件", []testSpotifyAccount{{name: "a-user", request: 5, dbLog: 1}}, "a-user", spotifyStateMissing},
		{"只有旧文件", []testSpotifyAccount{{name: "a-user", state: 5, dbLog: 1}}, "a-user", spotifyStateLive},
		{"旧文件在写,没有元数据库", []testSpotifyAccount{{name: "a-user", state: 5}}, "a-user", spotifyStateLive},
		{"新旧都有,旧的陈旧", []testSpotifyAccount{{name: "a-user", state: 900, request: 5, dbLog: 1}}, "a-user", spotifyStateStale},
		{"新旧都有,旧的更新", []testSpotifyAccount{{name: "a-user", state: 5, request: 900, dbLog: 1}}, "a-user", spotifyStateLive},
		{"旧版多账号:按状态文件选,不看元数据库", []testSpotifyAccount{
			{name: "a-user", state: 900, dbLog: 1}, {name: "b-user", state: 5, dbLog: 60}}, "b-user", spotifyStateLive},
		{"新版多账号:按元数据库里的文件选,不看目录自己的时间", []testSpotifyAccount{
			{name: "a-user", request: 900, dbLog: 800, dbTable: 900, dbDirAt: 1},
			{name: "b-user", request: 5, dbLog: 2, dbTable: 600, dbDirAt: 600}}, "b-user", spotifyStateMissing},
		{"元数据库刚合并完,最新的是表文件", []testSpotifyAccount{
			{name: "a-user", request: 5, dbLog: 40, dbTable: 1}, {name: "b-user", request: 90, dbLog: 20, dbTable: 60}}, "a-user", spotifyStateMissing},
		{"旧文件留在另一个账号里,不被它带偏", []testSpotifyAccount{
			{name: "a-user", state: 900, dbLog: 900}, {name: "b-user", request: 5, dbLog: 1}}, "b-user", spotifyStateStale},
		{"旧文件陈旧,元数据库一份都没有:不退回旧文件那个目录", []testSpotifyAccount{{name: "a-user", state: 900, request: 5}}, "", spotifyStateStale},
		{"账号目录是空的", []testSpotifyAccount{{name: "a-user"}}, "", spotifyStateMissing},
		{"没有账号", nil, "", spotifyStateNoAccount},
	} {
		t.Run(c.name, func(t *testing.T) {
			root := testSpotifyAccounts(t, c.accounts...)
			want := ""
			if c.want != "" {
				want = filepath.Join(root, c.want)
			}
			dir, state := spotifyLocateUserDir()
			if dir != want || state != c.state {
				t.Errorf("得到 %q 状态 %d,期望 %q 状态 %d", dir, state, want, c.state)
			}
			if got := spotifyActiveUserDir(); got != want {
				t.Errorf("spotifyActiveUserDir 得到 %q,期望 %q", got, want)
			}
		})
	}
	t.Run("没装过 Spotify", func(t *testing.T) {
		old := spotifyISRCUsersDirOverride
		spotifyISRCUsersDirOverride = filepath.Join(t.TempDir(), "没有这个目录")
		t.Cleanup(func() { spotifyISRCUsersDirOverride = old })
		if dir, state := spotifyLocateUserDir(); dir != "" || state != spotifyStateNoAccount {
			t.Errorf("得到 %q 状态 %d", dir, state)
		}
	})
}

// captureSpotifyStateNotes 接住日志,并把漂移计数和「上次记过的状态」换成空的。
func captureSpotifyStateNotes(t *testing.T) *bytes.Buffer {
	t.Helper()
	parserDriftMu.Lock()
	savedDrift, savedPath := parserDrift, parserDriftPath
	parserDrift, parserDriftPath = map[string]*parserDriftEntry{}, ""
	parserDriftMu.Unlock()
	spotifyStateLoggedMu.Lock()
	savedLogged := spotifyStateLogged
	spotifyStateLogged = spotifyStateNoAccount
	spotifyStateLoggedMu.Unlock()
	var buf bytes.Buffer
	prev := log.Writer()
	log.SetOutput(&buf)
	t.Cleanup(func() {
		log.SetOutput(prev)
		parserDriftMu.Lock()
		parserDrift, parserDriftPath = savedDrift, savedPath
		parserDriftMu.Unlock()
		spotifyStateLoggedMu.Lock()
		spotifyStateLogged = savedLogged
		spotifyStateLoggedMu.Unlock()
	})
	return &buf
}

func spotifyStateDriftStreak() int { return testDriftStreak(spotifyStateParserName) }

func testDriftStreak(name string) int {
	parserDriftMu.Lock()
	defer parserDriftMu.Unlock()
	if e := parserDrift[name]; e != nil {
		return e.Streak
	}
	return 0
}

// 状态文件没了:每次换歌都计进解析漂移,日志只在情况变化时打一行;文件回来、解得出来就清零。
func TestSpotifyUpcomingReportsMissingStateFile(t *testing.T) {
	newTestSpotifyEnv(t, testSpotifyState([][]int{{1, 2, 3}}, 1), testSpotifyMetas(1, 2, 3))
	logs := captureSpotifyStateNotes(t)
	path := filepath.Join(spotifyActiveUserDir(), spotifyStateFileName)
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	asked := false
	spotifyShuffling = func() (bool, bool) { asked = true; return false, true }
	for i := 0; i < parserDriftThreshold; i++ {
		if got, ok := spotifyUpcoming("甲", "歌1", 5); ok {
			t.Fatalf("没有状态文件不该取到,却返回了 %+v", got)
		}
	}
	if asked {
		t.Error("没有状态文件时不用去问随机状态")
	}
	if n := spotifyStateDriftStreak(); n != parserDriftThreshold {
		t.Errorf("漂移计数该是 %d,得到 %d", parserDriftThreshold, n)
	}
	if n := strings.Count(logs.String(), "spotify upcoming: context_player_state_restore is missing"); n != 1 {
		t.Errorf("该只打一行日志,实际 %d 行:\n%s", n, logs)
	}
	if err := os.WriteFile(path, testSpotifyState([][]int{{1, 2, 3}}, 1), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, ok := spotifyUpcoming("甲", "歌1", 5); !ok || spotifyStateDriftStreak() != 0 {
		t.Errorf("状态文件回来之后该取到并清零,ok=%v 计数=%d", ok, spotifyStateDriftStreak())
	}
}

// 旧版留下的状态文件不再更新:即使里面的当前曲目恰好就是在播的这首,也不拿它的曲目表当待播。
func TestSpotifyUpcomingIgnoresStaleStateFile(t *testing.T) {
	newTestSpotifyEnv(t, testSpotifyState([][]int{{1, 2, 3}}, 1), testSpotifyMetas(1, 2, 3))
	logs := captureSpotifyStateNotes(t)
	dir := spotifyActiveUserDir()
	if _, ok := spotifyUpcoming("甲", "歌1", 5); !ok {
		t.Fatal("状态文件还在写时该取到")
	}
	if err := os.WriteFile(filepath.Join(dir, spotifyPlayRequestFileName), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-24 * time.Hour)
	if err := os.Chtimes(filepath.Join(dir, spotifyStateFileName), old, old); err != nil {
		t.Fatal(err)
	}
	if got, ok := spotifyUpcoming("甲", "歌1", 5); ok {
		t.Errorf("陈旧的状态文件不该当真,却返回了 %+v", got)
	}
	// 改读新版的文件;那份在这里是坏的,漂移记在新版名下。
	if spotifyStateDriftStreak() != 0 || testDriftStreak(spotifyListPlayerParserName) != 1 ||
		!strings.Contains(logs.String(), "is older than list_player_play_request, the client is not saving its play queue there; reading the list_player files instead") {
		t.Errorf("该改读新版文件并记日志,日志:\n%s", logs)
	}
}

// 没有账号目录(没装、没登录过):不打日志、不计漂移。
func TestSpotifyUpcomingQuietWithoutAccount(t *testing.T) {
	testSpotifyAccounts(t)
	logs := captureSpotifyStateNotes(t)
	if _, ok := spotifyUpcoming("甲", "歌1", 5); ok || spotifyStateDriftStreak() != 0 || logs.Len() != 0 {
		t.Errorf("不该有任何动静,计数=%d 日志:\n%s", spotifyStateDriftStreak(), logs)
	}
}

// 没有状态文件的账号目录里,客户端缓存照样读得到:同专辑曲目表、专辑 / 歌手 ID。
func TestSpotifyClientCacheWithoutStateFile(t *testing.T) {
	newTestSpotifyAlbumEnv(t, true, true)
	if err := os.Remove(filepath.Join(spotifyActiveUserDir(), spotifyStateFileName)); err != nil {
		t.Fatal(err)
	}
	if tracks, ok := spotifyAlbumTracks("甲", "歌1", "专辑1"); !ok || len(tracks) != 3 {
		t.Errorf("该取到专辑里有元数据的 3 首,得到 ok=%v %+v", ok, tracks)
	}
	albumID, _ := testSpotifyID(100)
	if ids := spotifyPlayingCatalogIDs("甲", "歌1"); ids.album != albumID {
		t.Errorf("专辑 ID 得到 %q,期望 %q", ids.album, albumID)
	}
}
