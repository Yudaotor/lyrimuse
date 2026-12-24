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

// 三家的播放队列文件一份都没有、客户端却在用着:每次换歌计一次漂移、日志只打一行;文件回来就清零。
// 说明不了客户端换写法的几种情形一律不出声。
func TestClientQueueFilesMissing(t *testing.T) {
	type player struct {
		name, bundle string
		queues       []*string // 可能写队列的几份
		inUse        []*string // 客户端在用时会写的
	}
	players := []player{
		{"qq", qqMusicBundleID, []*string{&qqUpcomingOverride}, []*string{&qqLocalDBOverride}},
		{"netease", neteaseMusicBundleID, []*string{&neteaseUpcomingOverride, &neteaseFMOverride}, []*string{&neteaseLocalDBOverride}},
		{"kugou", kugouMusicBundleID, []*string{&kugouQueuePlistOverride, &kugouUpcomingOverride}, []*string{&kugouConfigPlistOverride, &kugouLibraryDBOverride}},
	}
	// setup 把这家的几份文件都指到临时目录里不存在的位置,交回日志。
	setup := func(t *testing.T, p player) *bytes.Buffer {
		dir := t.TempDir()
		for i, v := range append(append([]*string{}, p.queues...), p.inUse...) {
			old := *v
			*v = filepath.Join(dir, "f"+string(rune('0'+i)))
			t.Cleanup(func() { *v = old })
		}
		logs := captureSpotifyStateNotes(t)
		clientQueueFilesMu.Lock()
		saved := clientQueueFilesMissing
		clientQueueFilesMissing = map[string]bool{}
		clientQueueFilesMu.Unlock()
		t.Cleanup(func() {
			clientQueueFilesMu.Lock()
			clientQueueFilesMissing = saved
			clientQueueFilesMu.Unlock()
		})
		return logs
	}
	change := func(p player) { upcomingFromQueue("甲", "歌", "专辑", p.bundle, 200, 5) }
	streak := func(p player) int { return testDriftStreak(p.name + "-queue-file") }
	quiet := func(t *testing.T, p player, logs *bytes.Buffer) {
		t.Helper()
		change(p)
		if streak(p) != 0 || strings.Contains(logs.String(), "missing") {
			t.Errorf("不该出声,计数=%d 日志:%s", streak(p), logs)
		}
	}
	for _, p := range players {
		t.Run(p.name, func(t *testing.T) {
			for i, used := range p.inUse {
				t.Run("在用着/"+string(rune('0'+i)), func(t *testing.T) {
					logs := setup(t, p)
					testWriteFile(t, *used, []byte("x"))
					for n := 1; n <= parserDriftThreshold; n++ {
						if change(p); streak(p) != n {
							t.Fatalf("第 %d 次换歌后计数是 %d", n, streak(p))
						}
					}
					if n := strings.Count(logs.String(), p.name+" upcoming: "); n != 1 {
						t.Errorf("该只打一行日志,得到 %d 行:%s", n, logs)
					}
					for _, q := range p.queues {
						testWriteFile(t, *q, []byte("x"))
						if change(p); streak(p) != 0 {
							t.Errorf("%s 回来了该清零,计数=%d", filepath.Base(*q), streak(p))
						}
						if err := os.Remove(*q); err != nil {
							t.Fatal(err)
						}
						change(p)
					}
				})
			}
			t.Run("没装、没用过", func(t *testing.T) { quiet(t, p, setup(t, p)) })
			t.Run("只剩很久没用的旧容器", func(t *testing.T) {
				logs := setup(t, p)
				old := time.Now().Add(-clientInUseWithin - time.Hour)
				for _, used := range p.inUse {
					testWriteFile(t, *used, []byte("x"))
					if err := os.Chtimes(*used, old, old); err != nil {
						t.Fatal(err)
					}
				}
				quiet(t, p, logs)
			})
			t.Run("客户端的库打不开", func(t *testing.T) {
				logs := setup(t, p)
				for _, used := range p.inUse {
					testWriteFile(t, *used, []byte("x"))
					if err := os.Chmod(*used, 0); err != nil {
						t.Fatal(err)
					}
				}
				quiet(t, p, logs)
			})
			for i := range p.queues {
				t.Run("队列目录没权限看/"+string(rune('0'+i)), func(t *testing.T) {
					logs := setup(t, p)
					testWriteFile(t, *p.inUse[0], []byte("x"))
					locked := filepath.Join(t.TempDir(), "locked")
					if err := os.Mkdir(locked, 0); err != nil {
						t.Fatal(err)
					}
					*p.queues[i] = filepath.Join(locked, "queue")
					quiet(t, p, logs)
				})
			}
		})
	}
	// 没有「完全磁盘访问」时各家的路径是空的(otherAppContainer)。
	t.Run("路径是空的", func(t *testing.T) {
		var buf bytes.Buffer
		prev := log.Writer()
		log.SetOutput(&buf)
		defer log.SetOutput(prev)
		used := filepath.Join(t.TempDir(), "used")
		testWriteFile(t, used, []byte("x"))
		noteClientQueueFiles("testplayer", []string{"", filepath.Join(t.TempDir(), "queue")}, []string{used})
		if testDriftStreak("testplayer-queue-file") != 0 || buf.Len() != 0 {
			t.Errorf("不该出声:%s", &buf)
		}
	})
}
