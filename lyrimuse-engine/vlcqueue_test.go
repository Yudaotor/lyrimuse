package main

import (
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"
)

// withVLCQueue 把问 App 换成固定的列表(repeating 为菜单三项的勾换成的档,current 为选中的那一行,-1 = 没有)。
func withVLCQueue(t *testing.T, repeating string, current int, tracks []pineQueueTrack) {
	t.Helper()
	for i := range tracks {
		tracks[i].File = ""
	}
	q := vlcQueueReply{Repeating: repeating, Tracks: tracks}
	if current >= 0 {
		q.Current = &current
	}
	b, err := json.Marshal(q)
	if err != nil {
		t.Fatal(err)
	}
	saved := vlcQueueAsk
	vlcQueueAsk = func() (string, bool) { return string(b), true }
	t.Cleanup(func() { vlcQueueAsk = saved })
}

// 按列表往后取;不循环到最后为止、全部循环接回开头、单曲循环不取;列表里没有当前这首、App 读不到都退回同专辑预取。
func TestVLCUpcomingFollowsPlaylist(t *testing.T) {
	withVLCQueue(t, "off", 1, pineTracks("A", "B", "C", "D"))
	if res, ok := vlcUpcoming("歌手B", "B", 5); !ok || pineGot(res) != "C,D" {
		t.Errorf("往后取: ok=%v %q", ok, pineGot(res))
	} else if res[0].album != "专辑" || res[0].duration != 200 || res[0].path != "" {
		t.Errorf("带专辑、时长,没有文件路径: %+v", res[0])
	}
	withVLCQueue(t, "off", 3, pineTracks("A", "B", "C", "D"))
	if _, ok := vlcUpcoming("歌手D", "D", 5); ok {
		t.Error("不循环时最后一首后面没有")
	}
	withVLCQueue(t, "all", 3, pineTracks("A", "B", "C", "D"))
	if res, ok := vlcUpcoming("歌手D", "D", 2); !ok || pineGot(res) != "A,B" {
		t.Errorf("全部循环接回开头: ok=%v %q", ok, pineGot(res))
	}
	withVLCQueue(t, "one", 1, pineTracks("A", "B", "C"))
	if res, ok := vlcUpcoming("歌手B", "B", 5); !ok || len(res) != 0 {
		t.Errorf("单曲循环没有要预取的: ok=%v %q", ok, pineGot(res))
	}
	withVLCQueue(t, "off", -1, pineTracks("A", "B"))
	if _, ok := vlcUpcoming("谁", "别处加进来的歌", 5); ok {
		t.Error("列表里没有当前这首要退回")
	}
	saved := vlcQueueAsk
	vlcQueueAsk = func() (string, bool) { return "", false }
	if _, ok := vlcUpcoming("歌手B", "B", 5); ok {
		t.Error("App 读不到列表要退回")
	}
	vlcQueueAsk = saved
}

// 选中的那一行对得上就按它(同一首在列表里出现两次时分得清是哪一次);用户点了别的行、选中的对不上时按歌名歌手找。
func TestVLCUpcomingPrefersSelectedRow(t *testing.T) {
	withVLCQueue(t, "off", 2, pineTracks("A", "B", "A", "C"))
	if res, ok := vlcUpcoming("歌手A", "A", 5); !ok || pineGot(res) != "C" {
		t.Errorf("选中第二个 A: ok=%v %q", ok, pineGot(res))
	}
	withVLCQueue(t, "off", -1, pineTracks("A", "B", "A", "C"))
	if res, ok := vlcUpcoming("歌手A", "A", 5); !ok || pineGot(res) != "B,A,C" {
		t.Errorf("没有选中时取第一个对得上的: ok=%v %q", ok, pineGot(res))
	}
	withVLCQueue(t, "off", 3, pineTracks("A", "B", "C", "D"))
	if res, ok := vlcUpcoming("歌手B", "B", 5); !ok || pineGot(res) != "C,D" {
		t.Errorf("选中的那一行对不上(用户点了别的行): ok=%v %q", ok, pineGot(res))
	}
	withVLCQueue(t, "off", 9, pineTracks("A", "B"))
	if res, ok := vlcUpcoming("歌手A", "A", 5); !ok || pineGot(res) != "B" {
		t.Errorf("选中的行号越界当没有: ok=%v %q", ok, pineGot(res))
	}
}

// 随机开着(单曲循环没开)时不按列表顺序,从整份列表里交一批候选;歌手空的行(视频、拆不出歌手的文件名)跳过。
func TestVLCUpcomingShuffleAndSkips(t *testing.T) {
	withVLCQueue(t, "shuffle", 1, pineTracks("A", "B", "C", "D"))
	res, ok := vlcUpcoming("歌手B", "B", 1)
	if !ok || len(res) != 3 || strings.Contains(","+pineGot(res)+",", ",B,") {
		t.Errorf("随机交除当前这首外的整份候选: ok=%v %q", ok, pineGot(res))
	}
	tracks := pineTracks("A", "视频", "C")
	tracks[1].Artist = ""
	withVLCQueue(t, "off", 0, tracks)
	if res, ok := vlcUpcoming("歌手A", "A", 5); !ok || pineGot(res) != "C" {
		t.Errorf("歌手空的行跳过: ok=%v %q", ok, pineGot(res))
	}
}

// 列表由 App 代读:请求种类 vlc_queue;分发接上;循环档的写法、键名两边一致。
func TestVLCQueueContract(t *testing.T) {
	reqPath, repPath := useAppQueryChannel(t, true)
	seen := fakePlayerQueryApp(t, reqPath, repPath, func(r appQueryRequest) *appQueryReply {
		return &appQueryReply{Schema: appQuerySchema, ID: r.ID, OK: true, Output: `{"tracks":[]}`}
	})
	if _, ok := vlcQueueAsk(); !ok {
		t.Fatal("应拿到 App 的应答")
	}
	select {
	case req := <-seen:
		if req.Kind != "vlc_queue" {
			t.Errorf("请求种类: %q", req.Kind)
		}
	case <-time.After(time.Second):
		t.Fatal("没看到请求")
	}
	src, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Local/VLCMenuControl.swift")
	if err != nil {
		t.Fatal(err)
	}
	for _, v := range []string{`return "one"`, `return "shuffle"`, `return s.repeating == .all ? "all" : "off"`,
		`public var tracks: [PinePlaylist.Track]`, `public var repeating: String?`, `public var current: Int?`} {
		if !strings.Contains(string(src), v) {
			t.Errorf("App 侧找不到 %s(两边一起改)", v)
		}
	}
	if !strings.Contains(readSwiftQueryServer(t), `case vlcQueue = "vlc_queue"`) {
		t.Error("App 侧查询种类没登记 vlc_queue")
	}
	b, err := os.ReadFile("upcoming.go")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(b), "case vlcBundleID:\n") || !containsCode(string(b), "return vlcUpcoming(artist, title, n)\n") {
		t.Error("upcomingFromQueue 里 VLC 没接上读列表")
	}
}
