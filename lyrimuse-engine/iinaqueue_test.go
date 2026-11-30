package main

import (
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"
)

// withIINAQueue 把问 App 换成固定的列表(repeating 为菜单两项循环的勾换成的档)。
func withIINAQueue(t *testing.T, repeating string, tracks []pineQueueTrack) {
	t.Helper()
	b, err := json.Marshal(pineQueueReply{Repeating: repeating, Tracks: tracks})
	if err != nil {
		t.Fatal(err)
	}
	saved := iinaQueueAsk
	iinaQueueAsk = func() (string, bool) { return string(b), true }
	t.Cleanup(func() { iinaQueueAsk = saved })
}

// 按菜单里的列表往后取;不循环到最后为止、列表循环接回开头、单曲循环不取;列表里没有当前这首、App 读不到都退回同专辑预取。
func TestIINAUpcomingFollowsMenuPlaylist(t *testing.T) {
	withIINAQueue(t, "off", pineTracks("A", "B", "C", "D"))
	if res, ok := iinaUpcoming("歌手B", "B", 5); !ok || pineGot(res) != "C,D" {
		t.Errorf("往后取: ok=%v %q", ok, pineGot(res))
	} else if res[0].path != "C.mp3" {
		t.Errorf("预取要带上文件路径(同目录 .lrc 靠它): %q", res[0].path)
	}
	withIINAQueue(t, "off", pineTracks("A", "B", "C", "D"))
	if _, ok := iinaUpcoming("歌手D", "D", 5); ok {
		t.Error("不循环时最后一首后面没有")
	}
	withIINAQueue(t, "all", pineTracks("A", "B", "C", "D"))
	if res, ok := iinaUpcoming("歌手D", "D", 2); !ok || pineGot(res) != "A,B" {
		t.Errorf("列表循环接回开头: ok=%v %q", ok, pineGot(res))
	}
	withIINAQueue(t, "one", pineTracks("A", "B", "C"))
	if res, ok := iinaUpcoming("歌手B", "B", 5); !ok || len(res) != 0 {
		t.Errorf("单曲循环没有要预取的: ok=%v %q", ok, pineGot(res))
	}
	withIINAQueue(t, "off", pineTracks("A", "B"))
	if _, ok := iinaUpcoming("谁", "别处加进来的歌", 5); ok {
		t.Error("列表里没有当前这首要退回")
	}
	saved := iinaQueueAsk
	iinaQueueAsk = func() (string, bool) { return "", false }
	if _, ok := iinaUpcoming("歌手B", "B", 5); ok {
		t.Error("App 读不到列表要退回")
	}
	iinaQueueAsk = saved
}

// 随机是把列表本身打乱:跳着点(手动选了隔一首的)也按列表顺序往后取,不当随机交整份候选。
func TestIINAUpcomingNeverInfersShuffle(t *testing.T) {
	withIINAQueue(t, "off", pineTracks("A", "B", "C", "D"))
	iinaUpcoming("歌手A", "A", 1)
	if res, ok := iinaUpcoming("歌手C", "C", 1); !ok || pineGot(res) != "D" {
		t.Errorf("跳着点也按列表: ok=%v %q", ok, pineGot(res))
	}
}

// 列表由 App 代读:请求种类 iina_queue;分发接上;循环档的写法两边一致。
func TestIINAQueueContract(t *testing.T) {
	reqPath, repPath := useAppQueryChannel(t, true)
	seen := fakePlayerQueryApp(t, reqPath, repPath, func(r appQueryRequest) *appQueryReply {
		return &appQueryReply{Schema: appQuerySchema, ID: r.ID, OK: true, Output: `{"tracks":[]}`}
	})
	if _, ok := iinaQueueAsk(); !ok {
		t.Fatal("应拿到 App 的应答")
	}
	select {
	case req := <-seen:
		if req.Kind != "iina_queue" {
			t.Errorf("请求种类: %q", req.Kind)
		}
	case <-time.After(time.Second):
		t.Fatal("没看到请求")
	}
	src, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Local/IINAControls.swift")
	if err != nil {
		t.Fatal(err)
	}
	for _, v := range []string{`return "all"`, `return "one"`, `return "off"`, `case iinaQueue = "iina_queue"`} {
		if !strings.Contains(string(src), v) && !strings.Contains(readSwiftQueryServer(t), v) {
			t.Errorf("App 侧找不到 %s(两边一起改)", v)
		}
	}
	b, err := os.ReadFile("upcoming.go")
	if err != nil {
		t.Fatal(err)
	}
	if !containsCode(string(b), "case iinaBundleID:\n") || !containsCode(string(b), "return iinaUpcoming(artist, title, n)\n") {
		t.Error("upcomingFromQueue 里 IINA 没接上读列表")
	}
}

func readSwiftQueryServer(t *testing.T) string {
	t.Helper()
	b, err := os.ReadFile("../lyrimuse/Sources/LyrimuseCore/Local/PlayerQueryServer.swift")
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}
