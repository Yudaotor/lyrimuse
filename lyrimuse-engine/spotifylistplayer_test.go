package main

import (
	"bytes"
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const testSpotifyListURI = "spotify:playlist:testlist"

// testListPlayer 是新版客户端一组文件的内容。零值:从 testSpotifyListURI 放第 1 首,没有随机、循环、队列、历史。
type testListPlayer struct {
	list        string // 空 = testSpotifyListURI
	tracks      []int  // 列表里的曲目编号;0 是播客单集,负数是本地文件
	dupUID      bool   // item_id 按编号造(默认按位置造,同一首歌出现两次 uid 也不同)
	truncated   bool
	noList      bool // 曲目表不在缓存里
	current     int  // 正在放第几项(从 0 起);放队列里的歌时不用
	provider    string
	uid, uri    string // 非空时代替按 current 算出来的
	query       []byte
	seed        string
	shuffleType uint64
	optShuffle  bool
	settings    []byte
	queue       []int // 手动加进队列的曲目编号,uid 依次是 testQueueUID(0)、testQueueUID(1) …
	queueList   string
	queueExtra  []byte // 接在队列文件后面的字段
	history     []byte
}

// testListUID 是第 pos 项的 item_id(十六进制前的字节)。
func (p testListPlayer) itemID(pos int) []byte {
	if p.dupUID {
		return []byte(fmt.Sprintf("%016x", p.tracks[pos])) // 按人生成的歌单:16 字节、跟着歌走
	}
	return []byte{0xab, 0, 0, 0, 0, 0, 0, 0, byte(pos >> 8), byte(pos)}
}

func (p testListPlayer) uidAt(pos int) string { return hex.EncodeToString(p.itemID(pos)) }

// testQueueUID 是手动入队第 i 首的 uid,照真机是 q 加 16 位十六进制。
func testQueueUID(i int) string { return fmt.Sprintf("q1a846aba0e264b%02x", 0xf0+i) }

func testSpotifyURI(n int) string {
	switch {
	case n == 0:
		return "spotify:episode:4rOoJ6Egrf8K2IrywzwOMk"
	case n < 0:
		return "spotify:local:someone:album:song:200"
	}
	id, _ := testSpotifyID(n)
	return "spotify:track:" + id
}

func testPlayed(track int, list, uid, request string) []byte {
	return pbBytes(1, pbMsg(pbStr(1, testSpotifyURI(track)), pbStr(2, list), pbStr(3, uid), pbBytes(4, pbVarint(1, 1790000000)), pbStr(6, request)))
}

func (p testListPlayer) listURI() string {
	if p.list == "" {
		return testSpotifyListURI
	}
	return p.list
}

func (p testListPlayer) request() []byte {
	uid, uri, provider := p.uid, p.uri, p.provider
	if uid == "" {
		uid = p.uidAt(p.current)
	}
	if uri == "" {
		uri = testSpotifyURI(p.tracks[p.current])
	}
	if provider == "" {
		provider = "context"
	}
	query := p.query
	if query == nil {
		query = pbMsg(pbStr(4, ""), pbVarint(15, 1)) // 真机上默认顺序的样子
	}
	shuffle := pbMsg(pbStr(3, uid), pbStr(5, ""))
	if p.seed != "" {
		shuffle = append(shuffle, pbStr(4, p.seed)...)
	}
	if p.shuffleType != 0 {
		shuffle = append(shuffle, pbVarint(1, p.shuffleType)...)
	}
	options := pbMsg(pbBytes(1, pbMsg(pbStr(1, uid), pbStr(2, uri), pbVarint(3, 1), pbStr(4, provider))), pbVarint(3, 1), pbVarint(6, 0), pbVarint(7, 0))
	if p.optShuffle {
		options = append(options, pbVarint(5, 1)...)
	}
	return pbMsg(pbBytes(1, pbMsg(pbStr(1, p.listURI()), pbBytes(2, query), pbBytes(4, options), pbVarint(7, 3), pbBytes(8, pbBytes(1, shuffle)))),
		pbBytes(2, pbVarint(1, 1790000000)))
}

func (p testListPlayer) queueFile() []byte {
	var out []byte
	for i, n := range p.queue {
		out = append(out, pbBytes(1, pbMsg(pbStr(1, testQueueUID(i)), pbStr(2, testSpotifyURI(n))))...)
	}
	list := p.queueList
	if list == "" {
		list = p.listURI()
	}
	return append(append(out, pbBytes(3, pbStr(1, list))...), p.queueExtra...)
}

func (p testListPlayer) listValue() []byte {
	var items []byte
	for i, n := range p.tracks {
		items = append(items, pbBytes(3, pbMsg(pbStr(1, testSpotifyURI(n)), pbBytes(2, pbMsg(pbVarint(2, 1790000000), pbBytes(12, p.itemID(i))))))...)
	}
	truncated := uint64(0)
	if p.truncated {
		truncated = 1
	}
	return pbMsg(pbStr(1, "revision"), pbBytes(5, pbMsg(pbVarint(1, 0), pbVarint(2, truncated), items)), pbVarint(17, 0))
}

func testListKey(uri string) string { return "!pl#slc#" + string(rune(len(uri))) + uri + "#" }

func testWriteFile(t *testing.T, path string, data []byte) {
	t.Helper()
	if err := os.WriteFile(path, data, 0o644); err != nil {
		t.Fatal(err)
	}
}

// newTestListPlayerEnv 造一个只有新版文件的账号目录,返回目录。曲目资料按 metas 写。
func newTestListPlayerEnv(t *testing.T, p testListPlayer, metas map[int]testSpotifyMeta) string {
	t.Helper()
	newTestSpotifyEnv(t, []byte("x"), metas)
	dir := spotifyScanUserDirs().stateDir
	if err := os.Remove(filepath.Join(dir, spotifyStateFileName)); err != nil {
		t.Fatal(err)
	}
	if !p.noList {
		testWriteTable(t, filepath.Join(dir, "primary.ldb", "000002.ldb"), []testLDBEntry{{key: testListKey(p.listURI()), seq: 1000, value: string(p.listValue())}}, 2, true)
	}
	testWriteFile(t, filepath.Join(dir, spotifyPlayRequestFileName), p.request())
	testWriteFile(t, filepath.Join(dir, spotifyQueueOperationsFileName), p.queueFile())
	settings := p.settings
	if settings == nil {
		settings = pbMsg(pbVarint(1, 1), pbVarint(4, 0), pbVarint(5, 0))
	}
	testWriteFile(t, filepath.Join(dir, spotifyPlaybackSettingsFileName), settings)
	testWriteFile(t, filepath.Join(dir, spotifyPlayHistoryFileName), p.history)
	return dir
}

func testTitles(tracks []upcomingTrack) string {
	var out []string
	for _, tr := range tracks {
		out = append(out, strings.TrimPrefix(tr.title, "歌"))
	}
	return strings.Join(out, " ")
}

func TestSpotifyListPlayerUpcoming(t *testing.T) {
	const list = testSpotifyListURI
	six := []int{1, 2, 3, 4, 5, 6}
	mix := testListPlayer{tracks: six, dupUID: true}
	repeatList := pbMsg(pbVarint(1, 1), pbVarint(5, 1))
	for _, c := range []struct {
		name  string
		p     testListPlayer
		title string // 播放器报的歌名,空 = 歌<正在放的编号>
		want  string // 接下来的编号;空 = 取不到,退回同专辑
	}{
		{"专辑按顺序", testListPlayer{list: "spotify:album:testalbum", tracks: six, current: 1}, "", "3 4 5 6"},
		{"歌单按顺序,只取五首", testListPlayer{tracks: []int{1, 2, 3, 4, 5, 6, 7, 8}, current: 1}, "", "3 4 5 6 7"},
		{"已点赞的歌曲,长列表中间", testListPlayer{list: "spotify:user:someone:collection", tracks: []int{8, 7, 6, 5, 4, 3, 2, 1}, current: 5}, "", "2 1"},
		{"放到最后一首,后面没有了", testListPlayer{tracks: six, current: 5}, "", ""},
		{"列表循环:放到最后接回开头", testListPlayer{tracks: six, current: 4, settings: repeatList}, "", "6 1 2 3 4"},
		{"列表循环,曲目表只存了一段:不接回开头", testListPlayer{tracks: six, current: 4, settings: repeatList, truncated: true}, "", "6"},
		{"同一首歌出现两次,按 uid 认是后一次", testListPlayer{tracks: []int{1, 2, 3, 1, 4, 5}, current: 3}, "", "4 5"},
		{"同一首歌出现两次,按 uid 认是前一次", testListPlayer{tracks: []int{1, 2, 3, 1, 4, 5}, current: 0}, "", "2 3 1 4 5"},
		{"单集和本地文件跳过", testListPlayer{tracks: []int{1, 0, 2, -1, 3}}, "", "2 3"},
		{"跳过的单集不占五首的名额", testListPlayer{tracks: []int{1, 0, 2, 3, 4, 5, 6, 7}}, "", "2 3 4 5 6"},
		{"缺资料的那首跳过", testListPlayer{tracks: []int{1, 2, 99, 3}}, "", "2 3"},

		{"手动入队的排在列表前面", testListPlayer{tracks: six, current: 1, queue: []int{7, 8}}, "", "7 8 3 4 5"},
		{"正在放队列里的第一首:先放完队列,再从插队前那首接着放",
			testListPlayer{tracks: six, provider: "queue", uid: testQueueUID(0), uri: testSpotifyURI(7), queue: []int{7, 8},
				history: pbMsg(testPlayed(7, list, testQueueUID(0), "r"), testPlayed(3, list, testListPlayer{}.uidAt(2), "r"), testPlayed(2, list, testListPlayer{}.uidAt(1), "r"))}, "歌7", "8 4 5 6"},
		{"正在放的队列歌已经不在队列文件里", testListPlayer{tracks: six, provider: "queue", uid: testQueueUID(5), uri: testSpotifyURI(7), queue: []int{8},
			history: testPlayed(3, list, testListPlayer{}.uidAt(2), "r")}, "歌7", "8 4 5 6"},
		{"放队列里的歌,历史里最近的是别的列表:只给队列", testListPlayer{tracks: six, provider: "queue", uid: testQueueUID(0), uri: testSpotifyURI(7), queue: []int{7, 8},
			history: testPlayed(3, "spotify:album:other", testListPlayer{}.uidAt(2), "r")}, "歌7", "8"},
		{"放队列里的歌,队列记的位置跟历史不一致:只给队列", testListPlayer{tracks: six, provider: "queue", uid: testQueueUID(0), uri: testSpotifyURI(7), queue: []int{7, 8},
			queueExtra: pbStr(2, testListPlayer{}.uidAt(4)), history: testPlayed(3, list, testListPlayer{}.uidAt(2), "r")}, "歌7", "8"},
		{"放队列里的歌,队列记的位置跟历史一致", testListPlayer{tracks: six, provider: "queue", uid: testQueueUID(0), uri: testSpotifyURI(7), queue: []int{7, 8},
			queueExtra: pbStr(2, testListPlayer{}.uidAt(2)), history: testPlayed(3, list, testListPlayer{}.uidAt(2), "r")}, "歌7", "8 4 5 6"},
		{"队列里隐藏的条目不算", testListPlayer{tracks: six, current: 3, queueExtra: pbBytes(1, pbMsg(pbStr(1, testQueueUID(9)), pbStr(2, testSpotifyURI(8)), pbVarint(7, 1)))}, "", "5 6"},
		{"改动只涉及队列里的歌", testListPlayer{tracks: six, current: 3, queue: []int{7},
			queueExtra: pbBytes(3, pbBytes(2, pbBytes(1, pbBytes(1, pbMsg(pbStr(1, testQueueUID(0)), pbStr(2, testSpotifyURI(7)))))))}, "", "7 5 6"},

		{"按人生成的歌单,顺序跟历史对得上", func() testListPlayer {
			p := mix
			p.current, p.history = 2, pbMsg(testPlayed(3, list, p.uidAt(2), "r"), testPlayed(2, list, p.uidAt(1), "r"))
			return p
		}(), "", "4 5 6"},
		{"按人生成的歌单,历史还没写进当前这首", func() testListPlayer {
			p := mix
			p.current, p.history = 2, testPlayed(2, list, p.uidAt(1), "r")
			return p
		}(), "", "4 5 6"},
		{"按人生成的歌单,列表换过内容", func() testListPlayer {
			p := mix
			p.current, p.history = 2, pbMsg(testPlayed(3, list, p.uidAt(2), "r"), testPlayed(5, list, p.uidAt(4), "r"))
			return p
		}(), "", ""},
		{"按人生成的歌单,上一首已经不在列表里", func() testListPlayer {
			p := mix
			p.current, p.history = 0, pbMsg(testPlayed(1, list, p.uidAt(0), "r"), testPlayed(9, list, strings.Repeat("9", 32), "r"))
			return p
		}(), "", ""},
		{"按人生成的歌单,另起的一次播放不拿来核对", func() testListPlayer {
			p := mix
			p.current, p.history = 2, pbMsg(testPlayed(3, list, p.uidAt(2), "r2"), testPlayed(5, list, p.uidAt(4), "r1"))
			return p
		}(), "", "4 5 6"},
		{"按人生成的歌单,放的第一首", func() testListPlayer {
			p := mix
			p.history = testPlayed(1, list, p.uidAt(0), "r")
			return p
		}(), "", "2 3 4 5 6"},
		{"按人生成的歌单,列表循环接回开头", func() testListPlayer {
			p := mix
			p.settings, p.history = repeatList, pbMsg(testPlayed(1, list, p.uidAt(0), "r"), testPlayed(6, list, p.uidAt(5), "r"))
			return p
		}(), "", "2 3 4 5 6"},
		{"普通歌单里跳着点,照样往下数", testListPlayer{tracks: six, current: 2,
			history: pbMsg(testPlayed(3, list, testListPlayer{}.uidAt(2), "r"), testPlayed(5, list, testListPlayer{}.uidAt(4), "r"))}, "", "4 5 6"},
		{"普通歌单里跳着点之后放队列里的歌:列表照样接着放", testListPlayer{tracks: six, provider: "queue", uid: testQueueUID(0), uri: testSpotifyURI(7), queue: []int{7, 8},
			history: pbMsg(testPlayed(3, list, testListPlayer{}.uidAt(2), "r"), testPlayed(5, list, testListPlayer{}.uidAt(4), "r"))}, "歌7", "8 4 5 6"},
		{"按人生成的歌单换过内容,正在放队列里的歌:只给队列", func() testListPlayer {
			p := mix
			p.provider, p.uid, p.uri, p.queue = "queue", testQueueUID(0), testSpotifyURI(7), []int{7, 8}
			p.history = pbMsg(testPlayed(3, list, p.uidAt(2), "r"), testPlayed(5, list, p.uidAt(4), "r"))
			return p
		}(), "歌7", "8"},

		{"正在放广告", testListPlayer{tracks: six, uri: "spotify:ad:abc"}, "广告", ""},
		{"随机:有种子", testListPlayer{tracks: six, seed: "stable:0011aabb"}, "", ""},
		{"随机:只有类型", testListPlayer{tracks: six, shuffleType: 1}, "", ""},
		{"随机:播放选项里开着", testListPlayer{tracks: six, optShuffle: true}, "", ""},
		{"随机开着时有队列也不给", testListPlayer{tracks: six, shuffleType: 2, queue: []int{7}}, "", ""},
		{"自动续播", testListPlayer{tracks: six, provider: "autoplay"}, "", ""},
		{"别的来源", testListPlayer{tracks: six, provider: "mft"}, "", ""},
		{"电台", testListPlayer{list: "spotify:station:track:abc", tracks: six}, "", ""},
		{"单曲", testListPlayer{list: "spotify:track:abc", tracks: six}, "", ""},
		{"列表排过序", testListPlayer{tracks: six, query: pbVarint(3, 11)}, "", ""},
		{"列表按文字筛选", testListPlayer{tracks: six, query: pbStr(2, "love")}, "", ""},
		{"列表只取一段", testListPlayer{tracks: six, query: pbBytes(4, pbVarint(2, 50))}, "", ""},
		{"逐首筛选挑掉一部分歌", testListPlayer{tracks: six, query: pbVarint(1, 5)}, "", ""},
		{"逐首筛选打包写、挑掉一部分歌", testListPlayer{tracks: six, query: pbBytes(1, []byte{1, 5})}, "", ""},
		{"查询字段写了但都是空的", testListPlayer{tracks: six, current: 3, query: pbMsg(pbStr(2, ""), pbVarint(3, 0), pbVarint(6, 0))}, "", "5 6"},
		{"逐首筛选只去掉不可播的", testListPlayer{tracks: six, current: 3, query: pbMsg(pbVarint(1, 1), pbBytes(1, []byte{3, 4}))}, "", "5 6"},
		{"在待播列表里拖过列表的歌", testListPlayer{tracks: six, queueExtra: pbBytes(3, pbBytes(2, pbBytes(3, pbStr(1, testListPlayer{}.uidAt(3)))))}, "", ""},
	} {
		t.Run(c.name, func(t *testing.T) {
			newTestListPlayerEnv(t, c.p, testSpotifyMetas(1, 2, 3, 4, 5, 6, 7, 8))
			// 队列文件里同一个快照字段写了两份时以带改动的为准,这里去掉默认的那份。
			if bytes.HasPrefix(c.p.queueExtra, []byte{3<<3 | 2}) {
				p := c.p
				p.queueExtra = nil
				head := bytes.TrimSuffix(p.queueFile(), pbBytes(3, pbStr(1, p.listURI())))
				testWriteFile(t, filepath.Join(spotifyScanUserDirs().requestDir, spotifyQueueOperationsFileName), append(head, c.p.queueExtra...))
			}
			captureSpotifyStateNotes(t)
			title := c.title
			if title == "" {
				title = fmt.Sprintf("歌%d", c.p.tracks[c.p.current])
			}
			got, ok := spotifyUpcoming("甲", title, 5)
			if testTitles(got) != c.want || ok != (c.want != "") {
				t.Errorf("得到 %q ok=%v,期望 %q", testTitles(got), ok, c.want)
			}
			if n := testDriftStreak(spotifyListPlayerParserName) + spotifyStateDriftStreak(); n != 0 {
				t.Errorf("认得出来的情形不该计漂移,计数=%d", n)
			}
		})
	}
}

// 单曲循环:下一首还是这首,没有要预取的,也不退回同专辑。设置文件优先于播放请求里开播那一刻的值。
func TestSpotifyListPlayerRepeatOne(t *testing.T) {
	p := testListPlayer{tracks: []int{1, 2, 3}, settings: pbMsg(pbVarint(1, 1), pbVarint(3, 1))}
	newTestListPlayerEnv(t, p, testSpotifyMetas(1, 2, 3))
	if got, ok := spotifyUpcoming("甲", "歌1", 5); !ok || len(got) != 0 {
		t.Errorf("单曲循环该是 ok=true 且没有歌,得到 ok=%v %+v", ok, got)
	}
}

// 设置文件不在时看播放请求里的循环。
func TestSpotifyListPlayerRepeatFromRequest(t *testing.T) {
	p := testListPlayer{tracks: []int{1, 2, 3}, current: 2}
	dir := newTestListPlayerEnv(t, p, testSpotifyMetas(1, 2, 3))
	if err := os.Remove(filepath.Join(dir, spotifyPlaybackSettingsFileName)); err != nil {
		t.Fatal(err)
	}
	if got, ok := spotifyUpcoming("甲", "歌3", 5); ok {
		t.Errorf("没开循环、放到最后一首,不该有:%+v", got)
	}
	req := bytes.Replace(p.request(), pbVarint(6, 0), pbVarint(6, 1), 1)
	testWriteFile(t, filepath.Join(dir, spotifyPlayRequestFileName), req)
	if got, _ := spotifyUpcoming("甲", "歌3", 5); testTitles(got) != "1 2" {
		t.Errorf("列表循环该接回开头,得到 %q", testTitles(got))
	}
}

// Spotify 自己报开着随机、文件里还没有:以报的为准,不给顺序。
func TestSpotifyListPlayerShuffleReportedByPlayer(t *testing.T) {
	newTestListPlayerEnv(t, testListPlayer{tracks: []int{1, 2, 3}}, testSpotifyMetas(1, 2, 3))
	spotifyShuffling = func() (bool, bool) { return true, true }
	if got, ok := spotifyUpcoming("甲", "歌1", 5); ok {
		t.Errorf("开着随机不该给顺序:%+v", got)
	}
}

// 换歌那一拍播放请求还停在上一首:不拿旧位置往后数;等的时候改写了就用新的,一直没改写就放弃。
func TestSpotifyListPlayerBehindCurrentTrack(t *testing.T) {
	p := testListPlayer{tracks: []int{1, 2, 3, 4}}
	dir := newTestListPlayerEnv(t, p, testSpotifyMetas(1, 2, 3, 4))
	captureSpotifyStateNotes(t)
	path := filepath.Join(dir, spotifyPlayRequestFileName)
	if got, ok := spotifyUpcoming("甲", "歌2", 5); ok {
		t.Fatalf("文件还停在歌1,不该拿它的位置往后数:%+v", got)
	}
	if n := testDriftStreak(spotifyListPlayerParserName); n != 0 {
		t.Errorf("刚改写过的文件没跟上不算漂移,计数=%d", n)
	}
	old := time.Now().Add(-spotifyListPlayerAbandonedAfter - time.Hour)
	if err := os.Chtimes(path, old, old); err != nil {
		t.Fatal(err)
	}
	if _, ok := spotifyUpcoming("甲", "歌2", 5); ok || testDriftStreak(spotifyListPlayerParserName) != 1 {
		t.Errorf("很久没改写过该计漂移,计数=%d", testDriftStreak(spotifyListPlayerParserName))
	}
	sleeps := 0
	oldSleep := spotifySleep
	t.Cleanup(func() { spotifySleep = oldSleep })
	spotifySleep = func(time.Duration) {
		if sleeps++; sleeps == 2 {
			p.current = 1
			testWriteFile(t, path, p.request())
		}
	}
	if got, _ := spotifyUpcoming("甲", "歌2", 5); testTitles(got) != "3 4" || sleeps != 2 {
		t.Errorf("改写之后该从歌2往后数,得到 %q,等了 %d 次", testTitles(got), sleeps)
	}
}

// 队列文件还停在上一个列表:里面的歌可能已经不作数,不拿来排在前面。
func TestSpotifyListPlayerQueueOfAnotherList(t *testing.T) {
	newTestListPlayerEnv(t, testListPlayer{tracks: []int{1, 2, 3}, queue: []int{7}, queueList: "spotify:album:previous"}, testSpotifyMetas(1, 2, 3, 7))
	if got, ok := spotifyUpcoming("甲", "歌1", 5); ok {
		t.Errorf("得到 %q", testTitles(got))
	}
}

// 文件坏了、字段变了、曲目表没有了:返回空、计一次漂移、不 panic;好了就清零。
func TestSpotifyListPlayerBrokenFiles(t *testing.T) {
	good := testListPlayer{tracks: []int{1, 2, 3}, queue: []int{4}}
	request, queue := good.request(), good.queueFile()
	for _, c := range []struct {
		name string
		p    testListPlayer
		file string
		data []byte
	}{
		{"播放请求截断", good, spotifyPlayRequestFileName, request[:len(request)/2]},
		{"播放请求是空的", good, spotifyPlayRequestFileName, nil},
		{"播放请求不是 protobuf", good, spotifyPlayRequestFileName, []byte("x")},
		{"播放请求换了字段号", good, spotifyPlayRequestFileName, pbBytes(3, []byte("spotify:playlist:a"))},
		{"播放请求里长度对不上", good, spotifyPlayRequestFileName, bytes.Replace(request, []byte(good.uidAt(0)), nil, 1)},
		{"播放请求里没有来源", good, spotifyPlayRequestFileName, bytes.Replace(request, pbStr(4, "context"), pbStr(9, "context"), 1)},
		{"设置文件坏了", good, spotifyPlaybackSettingsFileName, []byte{0xff}},
		{"队列文件截断", good, spotifyQueueOperationsFileName, queue[:len(queue)-3]},
		{"队列条目没有地址", good, spotifyQueueOperationsFileName, pbBytes(1, pbStr(5, "abc"))},
		{"曲目表不在缓存里", testListPlayer{tracks: []int{1, 2, 3}, noList: true}, "", nil},
		{"曲目表里没有这个 uid", testListPlayer{tracks: []int{1, 2, 3}, uid: strings.Repeat("ee", 10)}, "", nil},
		{"uid 对上、歌对不上", testListPlayer{tracks: []int{2, 1, 3}, uri: testSpotifyURI(1)}, "", nil},
	} {
		t.Run(c.name, func(t *testing.T) {
			dir := newTestListPlayerEnv(t, c.p, testSpotifyMetas(1, 2, 3, 4))
			captureSpotifyStateNotes(t)
			if c.file != "" {
				testWriteFile(t, filepath.Join(dir, c.file), c.data)
			}
			if got, ok := spotifyUpcoming("甲", "歌1", 5); ok || len(got) != 0 {
				t.Errorf("不该取到,得到 %+v", got)
			}
			if n := testDriftStreak(spotifyListPlayerParserName); n != 1 {
				t.Errorf("该计一次漂移,得到 %d", n)
			}
			if c.file == "" {
				return
			}
			testWriteFile(t, filepath.Join(dir, spotifyPlayRequestFileName), request)
			testWriteFile(t, filepath.Join(dir, spotifyQueueOperationsFileName), queue)
			testWriteFile(t, filepath.Join(dir, spotifyPlaybackSettingsFileName), nil)
			if got, _ := spotifyUpcoming("甲", "歌1", 5); testTitles(got) != "4 2 3" || testDriftStreak(spotifyListPlayerParserName) != 0 {
				t.Errorf("文件好了该取到并清零,得到 %q 计数=%d", testTitles(got), testDriftStreak(spotifyListPlayerParserName))
			}
		})
	}
}

// 曲目表只存了一段、在放的这首不在里面:取不到,但不是格式变了,不计漂移;在那一段里却跟播放请求对不上仍计。
func TestSpotifyListPlayerPartialList(t *testing.T) {
	for _, c := range []struct {
		name  string
		p     testListPlayer
		drift int
	}{
		{"不在那一段里", testListPlayer{tracks: []int{1, 2, 3}, uid: strings.Repeat("ee", 10), truncated: true}, 0},
		{"在那一段里、歌对不上", testListPlayer{tracks: []int{2, 1, 3}, uri: testSpotifyURI(1), truncated: true}, 1},
	} {
		newTestListPlayerEnv(t, c.p, testSpotifyMetas(1, 2, 3))
		captureSpotifyStateNotes(t)
		if got, ok := spotifyUpcoming("甲", "歌1", 5); ok || len(got) != 0 {
			t.Errorf("%s: 不该取到,得到 %+v", c.name, got)
		}
		if n := testDriftStreak(spotifyListPlayerParserName); n != c.drift {
			t.Errorf("%s: 漂移计数 %d,要 %d", c.name, n, c.drift)
		}
	}
}

// 任意截断都不 panic,也给不出歌单之外的顺序。
func TestSpotifyListPlayerTruncatedAnywhere(t *testing.T) {
	p := testListPlayer{tracks: []int{1, 2, 3}}
	dir := newTestListPlayerEnv(t, p, testSpotifyMetas(1, 2, 3))
	captureSpotifyStateNotes(t)
	raw := p.request()
	for i := range raw {
		testWriteFile(t, filepath.Join(dir, spotifyPlayRequestFileName), raw[:i])
		if r := spotifyReadListPlayer(dir, "甲", "歌1", false); r.outcome == spotifyListPlayerReady && len(r.ids) != 2 {
			t.Fatalf("截到 %d 字节给出 %d 首", i, len(r.ids))
		}
	}
	value := p.listValue()
	for i := range value {
		table := filepath.Join(dir, "primary.ldb", "000002.ldb")
		testWriteTable(t, table, []testLDBEntry{{key: testListKey(testSpotifyListURI), seq: 1000, value: string(value[:i])}}, 2, true)
		if items, _, err := spotifyListItems(dir, testSpotifyListURI); err == nil && len(items) != 3 {
			t.Fatalf("曲目表截到 %d 字节给出 %d 首", i, len(items))
		}
	}
}

// 新旧两版的文件都在时按哪种更新来读:升级后留下的旧文件不当真,降级回旧版之后切回旧文件。
func TestSpotifyUpcomingPicksClientVersion(t *testing.T) {
	p := testListPlayer{tracks: []int{1, 5, 6}} // 新版文件说接下来是 5、6;旧版说是 2、3
	dir := newTestListPlayerEnv(t, p, testSpotifyMetas(1, 2, 3, 5, 6))
	captureSpotifyStateNotes(t)
	statePath, requestPath := filepath.Join(dir, spotifyStateFileName), filepath.Join(dir, spotifyPlayRequestFileName)
	at := func(path string, ago time.Duration) {
		t.Helper()
		when := time.Now().Add(-ago)
		if err := os.Chtimes(path, when, when); err != nil {
			t.Fatal(err)
		}
	}
	expect := func(when, want string) {
		t.Helper()
		if got, _ := spotifyUpcoming("甲", "歌1", 5); testTitles(got) != want {
			t.Errorf("%s:得到 %q,期望 %q", when, testTitles(got), want)
		}
	}
	expect("只有新版文件", "5 6")
	testWriteFile(t, statePath, testSpotifyState([][]int{{1, 2, 3}}, 1))
	at(statePath, 24*time.Hour)
	at(requestPath, time.Minute)
	expect("升级后留着旧文件", "5 6")
	at(statePath, time.Second)
	expect("降级回旧版", "2 3")
	at(requestPath, 0)
	expect("再次升级", "5 6")
	if err := os.Remove(requestPath); err != nil {
		t.Fatal(err)
	}
	expect("只有旧版文件", "2 3")
}

// 降级后第一次换歌:旧版还没改写状态文件时读到的是新版留下的那份,等的时候旧版写好了就改读旧版。
func TestSpotifyUpcomingFollowsDowngradeWhileWaiting(t *testing.T) {
	dir := newTestListPlayerEnv(t, testListPlayer{tracks: []int{5, 6}}, testSpotifyMetas(1, 2, 3, 5, 6))
	captureSpotifyStateNotes(t)
	noteParserUnrecognized(spotifyListPlayerParserName, "x")
	old := time.Now().Add(-time.Hour)
	if err := os.Chtimes(filepath.Join(dir, spotifyPlayRequestFileName), old, old); err != nil {
		t.Fatal(err)
	}
	oldSleep := spotifySleep
	t.Cleanup(func() { spotifySleep = oldSleep })
	spotifySleep = func(time.Duration) {
		testWriteFile(t, filepath.Join(dir, spotifyStateFileName), testSpotifyState([][]int{{1, 2, 3}}, 1))
	}
	if got, _ := spotifyUpcoming("甲", "歌1", 5); testTitles(got) != "2 3" {
		t.Errorf("得到 %q", testTitles(got))
	}
	if n := testDriftStreak(spotifyListPlayerParserName); n != 0 {
		t.Errorf("旧版读出来之后,新版那组文件的计数该清掉,得到 %d", n)
	}
}

// 新版读得出来就清掉旧文件那一项的计数。
func TestSpotifyListPlayerClearsStateFileDrift(t *testing.T) {
	newTestListPlayerEnv(t, testListPlayer{tracks: []int{1, 2}}, testSpotifyMetas(1, 2))
	captureSpotifyStateNotes(t)
	noteParserUnrecognized(spotifyStateParserName, "x")
	if _, ok := spotifyUpcoming("甲", "歌1", 5); !ok || spotifyStateDriftStreak() != 0 {
		t.Errorf("ok=%v 计数=%d", ok, spotifyStateDriftStreak())
	}
}

// 多账号:读最近改写过播放请求的那个。
func TestSpotifyListPlayerNewestAccount(t *testing.T) {
	root := testSpotifyAccounts(t, testSpotifyAccount{name: "a-user", request: 90, dbLog: 1}, testSpotifyAccount{name: "b-user", request: 5, dbLog: 60})
	if src, ok := spotifyLocateQueueSource(); !ok || !src.listPlayer || src.dir != filepath.Join(root, "b-user") {
		t.Errorf("得到 %+v ok=%v", src, ok)
	}
}

// 放到一半加进队列:标记跟着队列内容变;没有队列、旧版客户端不按文件变化重读。
func TestSpotifyQueueStamp(t *testing.T) {
	p := testListPlayer{tracks: []int{1, 2}}
	dir := newTestListPlayerEnv(t, p, testSpotifyMetas(1, 2))
	if s := upcomingQueueStamp(spotifyBundleID); s != "" {
		t.Errorf("没有队列该是空的,得到 %q", s)
	}
	seen := map[string]bool{"": true}
	for _, q := range [][]int{{7}, {7, 8}, {8, 7}} {
		p.queue = q
		testWriteFile(t, filepath.Join(dir, spotifyQueueOperationsFileName), p.queueFile())
		s := upcomingQueueStamp(spotifyBundleID)
		if seen[s] {
			t.Errorf("队列 %v 的标记跟之前的重了", q)
		}
		seen[s] = true
	}
	testWriteFile(t, filepath.Join(dir, spotifyStateFileName), testSpotifyState([][]int{{1, 2}}, 1))
	old := time.Now().Add(-time.Hour)
	if err := os.Chtimes(filepath.Join(dir, spotifyPlayRequestFileName), old, old); err != nil {
		t.Fatal(err)
	}
	if s := upcomingQueueStamp(spotifyBundleID); s != "" {
		t.Errorf("旧版客户端该是空的,得到 %q", s)
	}
}

// 日志里不带账号编号。
func TestSpotifyURIKindHidesAccount(t *testing.T) {
	for uri, want := range map[string]string{
		"spotify:album:abc": "album", "spotify:user:someone:collection": "collection", "spotify:station:track:abc": "station", "": "unknown list",
	} {
		if got := spotifyURIKind(uri); got != want {
			t.Errorf("%q 得到 %q,期望 %q", uri, got, want)
		}
	}
}
