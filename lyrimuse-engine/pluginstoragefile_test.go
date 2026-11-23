package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"math/rand/v2"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

// storageFixture 是测试里一个装着的插件的目录(里面有 plugin.js)和接在它的 storage.json 上的存储。
type storageFixture struct {
	t    *testing.T
	dir  string
	path string

	mu     sync.Mutex
	logged []string
}

func newStorageFixture(t *testing.T) *storageFixture {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "org.example.stored")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, pluginScriptFileName), []byte("// fixture\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	return &storageFixture{t: t, dir: dir, path: filepath.Join(dir, pluginStorageFileName)}
}

// open 另开一份存储:同一个文件上的第二份就是「另一个引擎进程」眼里的样子。
func (f *storageFixture) open() *pluginFileStorage {
	return newPluginFileStorage(f.path, "plugin:org.example.stored", func(format string, args ...any) {
		f.mu.Lock()
		f.logged = append(f.logged, fmt.Sprintf(format, args...))
		f.mu.Unlock()
	})
}

func (f *storageFixture) logs() string {
	f.mu.Lock()
	defer f.mu.Unlock()
	return strings.Join(f.logged, "\n")
}

// files:插件目录里现在有哪些文件(按名字排)。
func (f *storageFixture) files() []string {
	f.t.Helper()
	entries, err := os.ReadDir(f.dir)
	if err != nil {
		f.t.Fatal(err)
	}
	names := make([]string, 0, len(entries))
	for _, e := range entries {
		names = append(names, e.Name())
	}
	return names
}

func (f *storageFixture) disk() string {
	f.t.Helper()
	data, err := os.ReadFile(f.path)
	if errors.Is(err, os.ErrNotExist) {
		return ""
	}
	if err != nil {
		f.t.Fatal(err)
	}
	return string(data)
}

func storedValue(t *testing.T, s pluginStorage, key string) string {
	t.Helper()
	value, found, err := s.Get(key)
	if err != nil {
		t.Fatal(err)
	}
	if !found {
		return "<none>"
	}
	return string(value)
}

func storedKeys(t *testing.T, s pluginStorage) string {
	t.Helper()
	keys, err := s.Keys()
	if err != nil {
		t.Fatal(err)
	}
	return strings.Join(keys, ",")
}

func mustStore(t *testing.T, s pluginStorage, key, value string, ttl time.Duration) {
	t.Helper()
	if err := s.Set(key, json.RawMessage(value), ttl); err != nil {
		t.Fatalf("写 %q:%v", key, err)
	}
}

// 写进去的东西落盘之后另一份存储(另一个进程、引擎重启之后)读得回来;值一个字节都不变;文件的格式钉在这里。
func TestPluginFileStoragePersists(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		f := newStorageFixture(t)
		s := f.open()
		mustStore(t, s, "token", `{"access":"<a&b>","at":[1, 2]}`, 0)
		mustStore(t, s, "nothing", `null`, 0)
		mustStore(t, s, "brief", `"x"`, 90*time.Second)
		mustStore(t, s, "k\"é\x01", `1`, 0)
		mustStore(t, s, "a<b&c>", `2`, 0)
		mustStore(t, s, "gone", `1`, 0)
		mine := json.RawMessage(`"caller"`)
		if err := s.Set("copied", mine, 0); err != nil {
			t.Fatal(err)
		}
		mine[1] = 'X'
		if existed, _ := s.Delete("gone"); !existed {
			t.Error("删掉刚写的键")
		}
		if existed, _ := s.Delete("never"); existed {
			t.Error("没有的键删的时候算没有")
		}
		if f.disk() != "" {
			t.Fatalf("还没到落盘的时候,盘上不该有文件:%s", f.disk())
		}
		if got := storedValue(t, s, "token"); got != `{"access":"<a&b>","at":[1, 2]}` {
			t.Errorf("没落盘的写入自己读得到:%s", got)
		}
		s.Flush()
		expires := time.Now().Add(90 * time.Second).UnixMilli()
		want := `{"version":1,"entries":{"a<b&c>":{"value":2},"brief":{"value":"x","expiresAt":` + strconv.FormatInt(expires, 10) + `},` +
			`"copied":{"value":"caller"},"k\"é\u0001":{"value":1},"nothing":{"value":null},"token":{"value":{"access":"<a&b>","at":[1, 2]}}}}` + "\n"
		if f.disk() != want {
			t.Fatalf("存储文件\n%s期望\n%s", f.disk(), want)
		}

		again := f.open()
		if got := storedKeys(t, again); got != "a<b&c>,brief,copied,k\"é\x01,nothing,token" {
			t.Errorf("重开之后的键:%q", got)
		}
		for key, want := range map[string]string{"token": `{"access":"<a&b>","at":[1, 2]}`, "nothing": "null", "brief": `"x"`, "k\"é\x01": "1", "gone": "<none>", "a<b&c>": "2", "copied": `"caller"`} {
			if got := storedValue(t, again, key); got != want {
				t.Errorf("重开之后 %q 是 %s,期望 %s", key, got, want)
			}
		}
		if existed, _ := again.Delete("nothing"); !existed {
			t.Error("重开之后删得掉盘上的键")
		}
		again.Flush()
		if got := storedKeys(t, f.open()); got != "a<b&c>,brief,copied,k\"é\x01,token" {
			t.Errorf("删除也落盘:%q", got)
		}
	})
}

// 过期时刻跟着落盘:重开之后到点照样过期;过期的键不再写回盘上、不占额度。
func TestPluginFileStorageKeepsExpiryAcrossRestarts(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		f := newStorageFixture(t)
		s := f.open()
		mustStore(t, s, "soon", `"s"`, 10*time.Second)
		mustStore(t, s, "later", `"l"`, time.Minute)
		mustStore(t, s, "kept", `"k"`, 0)
		s.Flush()
		time.Sleep(4 * time.Second)

		again := f.open()
		if got := storedKeys(t, again); got != "kept,later,soon" {
			t.Fatalf("重开之后:%s", got)
		}
		time.Sleep(6*time.Second - time.Nanosecond)
		if got := storedValue(t, again, "soon"); got != `"s"` {
			t.Errorf("差 1 纳秒还没过期:%s", got)
		}
		time.Sleep(time.Nanosecond)
		if got := storedValue(t, again, "soon"); got != "<none>" {
			t.Errorf("重开之后到点照样过期:%s", got)
		}
		if existed, _ := again.Delete("soon"); existed {
			t.Error("过期的键删的时候算没有")
		}
		if !strings.Contains(f.disk(), `"soon"`) {
			t.Error("只是过期、没有新写入时不重写文件")
		}
		// 过期的键让出额度:它在盘上占着也不算。
		quoted := func(n int) string { return `"` + strings.Repeat("v", n-2) + `"` }
		room := pluginStorageQuotaBytes - len("kept") - 3 - len("later") - 3 - len("big")
		mustStore(t, again, "big", quoted(room), 0)
		again.Flush()
		if disk := f.disk(); strings.Contains(disk, `"soon"`) || !strings.Contains(disk, `"later"`) {
			t.Errorf("落盘时过期的键不写回去:%.200s", disk)
		}
		// 再过一小时 later 也过期了:新开的一份读到的只有没过期的,文件不算坏。
		third := f.open()
		time.Sleep(time.Hour)
		if got := storedKeys(t, third); got != "big,kept" || f.logs() != "" {
			t.Errorf("一小时后:%s;日志 %q", got, f.logs())
		}
	})
}

// 额度的边界跟进程内的那一份一样:正好用满写得进,多 1 字节不写、原来的内容不变;盘上已有的也算在里面。
func TestPluginFileStorageQuota(t *testing.T) {
	f := newStorageFixture(t)
	s := f.open()
	quoted := func(n int) json.RawMessage { return json.RawMessage(`"` + strings.Repeat("v", n-2) + `"`) }
	mustStore(t, s, "small", string(quoted(100)), 0)
	s.Flush()
	s = f.open()
	room := pluginStorageQuotaBytes - len("small") - 100 - len("big")
	if err := s.Set("big", quoted(room+1), 0); !errors.Is(err, errPluginStorageQuota) {
		t.Errorf("多 1 字节就超额度:%v", err)
	}
	if got := storedKeys(t, s); got != "small" {
		t.Errorf("超额度的不写:%s", got)
	}
	if err := s.Set("big", quoted(room), 0); err != nil {
		t.Errorf("正好用满额度写得进:%v", err)
	}
	if err := s.Set("big", quoted(room), time.Minute); err != nil {
		t.Errorf("换掉同一个键不重复算它原来的大小:%v", err)
	}
	if err := s.Set("small", quoted(101), 0); !errors.Is(err, errPluginStorageQuota) {
		t.Errorf("换成大 1 字节的值就超:%v", err)
	}
	if err := s.Set("x", quoted(2), 0); !errors.Is(err, errPluginStorageQuota) {
		t.Errorf("满了之后再小的也写不进:%v", err)
	}
	s.Flush()
	again := f.open()
	if got := storedKeys(t, again); got != "big,small" || len(storedValue(t, again, "small")) != 100 || f.logs() != "" {
		t.Errorf("正好用满额度的文件读得回来:%s;日志 %q", got, f.logs())
	}
}

// 写了一个带过期时间的键,还没落盘它就过期了:这个键就是没了,盘上它原来的值不会回来,也不占别的写入的地方。
func TestPluginFileStorageExpiredBeforeItWasSaved(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		f := newStorageFixture(t)
		s := f.open()
		mustStore(t, s, "k", `"old"`, 0)
		s.Flush()
		quoted := func(n int) string { return `"` + strings.Repeat("v", n-2) + `"` }
		mustStore(t, s, "k", quoted(200000), time.Second)
		time.Sleep(pluginStorageFlushDelay - time.Millisecond)
		mustStore(t, s, "other", quoted(100000), 0)
		s.Flush()
		if got := storedKeys(t, s); got != "other" || f.logs() != "" {
			t.Errorf("落盘之后自己看到的:%s;日志 %q", got, f.logs())
		}
		if got := storedKeys(t, f.open()); got != "other" {
			t.Errorf("盘上:%s", got)
		}
	})
}

// 落盘的存储跟进程内的那一份对同一串操作给出同样的结果(读到什么、哪一次超额度、哪些键还在),中途落盘、
// 重开都不改变结果。
func TestPluginStorageImplementationsAgree(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		f := newStorageFixture(t)
		file := f.open()
		memory := newPluginMemoryStorage()
		rng := rand.New(rand.NewPCG(20261124, 7))
		keys := []string{"a", "b", "token", "ké", strings.Repeat("K", pluginMaxStorageKeyBytes), "c", "d", "e"}
		sizes := []int{2, 3, 40, 1000, 30000, 70000, 130000, pluginStorageQuotaBytes - 2}
		refused := 0
		for step := range 4000 {
			key := keys[rng.IntN(len(keys))]
			var a, b string
			switch op := rng.IntN(10); {
			case op < 4:
				value := json.RawMessage(`"` + strings.Repeat(string(rune('a'+step%26)), sizes[rng.IntN(len(sizes))]-2) + `"`)
				ttl := time.Duration(0)
				if rng.IntN(3) == 0 {
					ttl = time.Duration(1+rng.IntN(20)) * time.Second
				}
				errA, errB := memory.Set(key, value, ttl), file.Set(key, value, ttl)
				a, b = fmt.Sprint(errA), fmt.Sprint(errB)
				if errors.Is(errA, errPluginStorageQuota) {
					refused++
				}
			case op < 6:
				existedA, _ := memory.Delete(key)
				existedB, _ := file.Delete(key)
				a, b = fmt.Sprint(existedA), fmt.Sprint(existedB)
			case op < 8:
				a, b = storedValue(t, memory, key), storedValue(t, file, key)
			case op < 9:
				a, b = storedKeys(t, memory), storedKeys(t, file)
			default:
				time.Sleep(time.Duration(rng.IntN(4000)) * time.Millisecond)
				switch rng.IntN(3) {
				case 0:
					file.Flush()
				case 1:
					file.Flush()
					file = f.open()
				}
			}
			if a != b {
				t.Fatalf("第 %d 步对不上:进程内 %.80s,落盘 %.80s", step, a, b)
			}
		}
		if refused < 50 {
			t.Fatalf("这串操作里只有 %d 次超额度,量不出额度算得一不一样", refused)
		}
		if f.logs() != "" {
			t.Errorf("不该有日志:%s", f.logs())
		}
	})
}

// 连着写很多次只落一次盘:头一次写入之后隔 pluginStorageFlushDelay 才写文件;之后的写入再等下一个间隔。
func TestPluginFileStorageWritesAreThrottled(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		f := newStorageFixture(t)
		s := f.open()
		var writes atomic.Int64
		s.write = func(path string, data []byte) error {
			writes.Add(1)
			return writeFileAtomicUnlogged(path, data)
		}
		if pluginStorageFlushDelay != 2*time.Second {
			t.Fatalf("落盘间隔是 %s,期望 2 秒", pluginStorageFlushDelay)
		}
		for i := range 100 {
			mustStore(t, s, "k"+strconv.Itoa(i%10), strconv.Itoa(i), 0)
		}
		time.Sleep(pluginStorageFlushDelay - time.Nanosecond)
		synctest.Wait()
		if writes.Load() != 0 || f.disk() != "" {
			t.Fatalf("间隔没到就写了 %d 次盘", writes.Load())
		}
		time.Sleep(time.Nanosecond)
		synctest.Wait()
		if writes.Load() != 1 || !strings.Contains(f.disk(), `"k9":{"value":99}`) {
			t.Fatalf("到点落一次盘:写了 %d 次,%s", writes.Load(), f.disk())
		}
		time.Sleep(time.Hour)
		synctest.Wait()
		if writes.Load() != 1 {
			t.Fatalf("没有新写入就不再写盘:%d 次", writes.Load())
		}
		mustStore(t, s, "late", `1`, 0)
		if existed, _ := s.Delete("k0"); !existed {
			t.Error("删得掉")
		}
		time.Sleep(pluginStorageFlushDelay)
		synctest.Wait()
		if disk := f.disk(); writes.Load() != 2 || !strings.Contains(disk, `"late"`) || strings.Contains(disk, `"k0"`) {
			t.Fatalf("之后的写入等下一个间隔:写了 %d 次,%s", writes.Load(), disk)
		}
		// 调用方提前落盘:定时器跟着取消。之后的写入从它自己那一刻起等满一个间隔,不会被原来那只定时器提前带走。
		mustStore(t, s, "early", `1`, 0)
		time.Sleep(pluginStorageFlushDelay / 2)
		s.Flush()
		if writes.Load() != 3 {
			t.Fatalf("Flush 当场落盘:%d 次", writes.Load())
		}
		s.Flush()
		mustStore(t, s, "after", `1`, 0)
		time.Sleep(pluginStorageFlushDelay - time.Nanosecond)
		synctest.Wait()
		if writes.Load() != 3 {
			t.Fatalf("提前落盘之后的写入要等满自己的间隔:%d 次", writes.Load())
		}
		time.Sleep(time.Hour)
		synctest.Wait()
		if writes.Load() != 4 {
			t.Fatalf("之后只再落一次盘:%d 次", writes.Load())
		}
	})
}

// 落盘是「写临时文件再改名」:每次落盘文件都是新的一个(不是往旧文件里写),不留临时文件;写不成时旧文件原样留着,
// 没落盘的写入留到下一次。
func TestPluginFileStorageReplacesTheFileAtomically(t *testing.T) {
	f := newStorageFixture(t)
	s := f.open()
	mustStore(t, s, "a", `1`, 0)
	s.Flush()
	first, err := os.Stat(f.path)
	if err != nil {
		t.Fatal(err)
	}
	before := f.disk()
	mustStore(t, s, "b", `2`, 0)
	s.Flush()
	second, err := os.Stat(f.path)
	if err != nil {
		t.Fatal(err)
	}
	if os.SameFile(first, second) {
		t.Error("第二次落盘该换成一个新文件,不是改写原来那个")
	}
	if got := f.files(); !slices.Equal(got, []string{pluginScriptFileName, pluginStorageFileName, pluginStorageFileName + ".lock"}) {
		t.Errorf("目录里不该留下临时文件:%v", got)
	}

	// 写到一半失败:旧文件一个字节都不变。
	after := f.disk()
	s.write = func(path string, data []byte) error { return errors.New("disk full") }
	mustStore(t, s, "c", `3`, 0)
	s.Flush()
	if f.disk() != after || !strings.Contains(f.logs(), "storage could not be saved, keeping the previous file: disk full") {
		t.Fatalf("写不成时旧文件原样留着并记一行日志:%s\n%s", f.disk(), f.logs())
	}
	if got := storedValue(t, s, "c"); got != "3" {
		t.Errorf("没落成盘的写入还在:%s", got)
	}
	// 目录写不了(真的写失败)也一样。
	s.write = writeFileAtomicUnlogged
	if err := os.Chmod(f.dir, 0o500); err != nil {
		t.Fatal(err)
	}
	s.Flush()
	if err := os.Chmod(f.dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if f.disk() != after {
		t.Fatalf("目录写不了时旧文件原样留着:%s", f.disk())
	}
	s.Flush()
	if disk := f.disk(); !strings.Contains(disk, `"c":{"value":3}`) || disk == before {
		t.Fatalf("写得了之后补上:%s", disk)
	}
	if got := storedKeys(t, f.open()); got != "a,b,c" {
		t.Errorf("重开之后:%s", got)
	}
}

// 存储文件用不了(不是合法 JSON、形状不对、超额度、太大、不是普通文件):按空存储起,坏文件改名留底、记一行日志,
// 插件照常能读写。
func TestPluginFileStorageSetsAsideAnUnusableFile(t *testing.T) {
	quoted := func(n int) string { return `"` + strings.Repeat("v", n-2) + `"` }
	entry := func(key, value string) string {
		return `{"version":1,"entries":{` + strconv.Quote(key) + `:{"value":` + value + `}}}`
	}
	padded := func(n int) string {
		body := entry("k", "1")
		return body + strings.Repeat(" ", n-len(body))
	}
	for _, c := range []struct {
		name, content string
		bad           bool
	}{
		{"不是 JSON", `{"version":1,"entries":{`, true},
		{"空文件", ``, true},
		{"别的版本", `{"version":2,"entries":{}}`, true},
		{"没有 entries", `{"version":1}`, true},
		{"entries 不是对象", `{"version":1,"entries":[]}`, true},
		{"空的键", entry("", "1"), true},
		{"键超长", entry(strings.Repeat("k", pluginMaxStorageKeyBytes+1), "1"), true},
		{"条目没有 value", `{"version":1,"entries":{"k":{}}}`, true},
		{"过期时刻是负数", `{"version":1,"entries":{"k":{"value":1,"expiresAt":-1}}}`, true},
		{"超额度 1 字节", entry("k", quoted(pluginStorageQuotaBytes)), true},
		{"文件太大", padded(pluginStorageMaxFileBytes + 1), true},
		{"正好用满额度", entry("k", quoted(pluginStorageQuotaBytes-1)), false},
		{"键正好 256 字节", entry(strings.Repeat("k", pluginMaxStorageKeyBytes), "1"), false},
		{"正好到大小上限", padded(pluginStorageMaxFileBytes), false},
		{"空的存储", `{"version":1,"entries":{}}`, false},
		{"超额度的是已经过期的条目", `{"version":1,"entries":{"old":{"value":` + quoted(pluginStorageQuotaBytes) + `,"expiresAt":1},"k":{"value":1}}}`, false},
	} {
		t.Run(c.name, func(t *testing.T) {
			f := newStorageFixture(t)
			if err := os.WriteFile(f.path, []byte(c.content), 0o644); err != nil {
				t.Fatal(err)
			}
			s := f.open()
			keys := storedKeys(t, s)
			kept, err := os.ReadFile(f.path + pluginStorageCorruptSuffix)
			if !c.bad {
				if !errors.Is(err, os.ErrNotExist) || f.logs() != "" || f.disk() != c.content {
					t.Fatalf("好文件不该被改名:%v,日志 %q", err, f.logs())
				}
				if wantKey := !strings.Contains(c.name, "空的存储"); (keys != "") != wantKey {
					t.Errorf("读出来的键 %.40q", keys)
				}
				return
			}
			if keys != "" {
				t.Errorf("坏文件按空存储起:%.40q", keys)
			}
			if err != nil || string(kept) != c.content || f.disk() != "" {
				t.Fatalf("坏文件该原样改名留底:%v", err)
			}
			if want := "lyrics: plugin:org.example.stored storage file is unusable, starting empty (kept as storage.json.corrupt)"; f.logs() != want {
				t.Errorf("日志 %q,期望 %q", f.logs(), want)
			}
			mustStore(t, s, "fresh", `1`, 0)
			s.Flush()
			if got := storedKeys(t, f.open()); got != "fresh" {
				t.Errorf("之后照常读写:%s", got)
			}
		})
	}
	for _, kind := range []string{"目录", "符号链接"} {
		t.Run(kind, func(t *testing.T) {
			f := newStorageFixture(t)
			target := filepath.Join(t.TempDir(), "elsewhere.json")
			if err := os.WriteFile(target, []byte(entry("k", "1")), 0o644); err != nil {
				t.Fatal(err)
			}
			var err error
			if kind == "目录" {
				err = os.Mkdir(f.path, 0o755)
			} else {
				err = os.Symlink(target, f.path)
			}
			if err != nil {
				t.Fatal(err)
			}
			s := f.open()
			if keys := storedKeys(t, s); keys != "" {
				t.Errorf("不是普通文件的按空存储起:%s", keys)
			}
			if _, err := os.Lstat(f.path + pluginStorageCorruptSuffix); err != nil || !strings.Contains(f.logs(), "unusable") {
				t.Fatalf("该改名留底:%v,日志 %q", err, f.logs())
			}
			mustStore(t, s, "fresh", `1`, 0)
			s.Flush()
			if st, err := os.Lstat(f.path); err != nil || !st.Mode().IsRegular() {
				t.Errorf("之后落盘的是普通文件:%v", err)
			}
			if raw, _ := os.ReadFile(target); string(raw) != entry("k", "1") {
				t.Errorf("符号链接指着的文件不该被动:%s", raw)
			}
		})
	}
	// 写的时候才发现盘上那份坏了(别的进程写坏的):同样留底,自己的写入照常落盘。
	t.Run("落盘时发现坏了", func(t *testing.T) {
		f := newStorageFixture(t)
		s := f.open()
		mustStore(t, s, "mine", `1`, 0)
		s.Flush()
		good := f.disk()
		// 换一个大小,改动时刻太近时也看得出文件变了。
		if err := os.WriteFile(f.path, []byte("garbage"), 0o644); err != nil {
			t.Fatal(err)
		}
		if existed, _ := s.Delete("mine"); existed {
			t.Error("盘上那份坏了,读到的是空存储")
		}
		mustStore(t, s, "next", `2`, 0)
		if err := os.WriteFile(f.path, []byte("garbage again"), 0o644); err != nil {
			t.Fatal(err)
		}
		s.Flush()
		if kept, _ := os.ReadFile(f.path + pluginStorageCorruptSuffix); string(kept) != "garbage again" || f.disk() == good {
			t.Fatalf("留底的是最近那份坏文件:%q", kept)
		}
		if got := storedKeys(t, f.open()); got != "next" {
			t.Errorf("落盘之后:%s", got)
		}
	})
}

// 两份存储接着同一个文件(两个引擎进程):各写各的键谁都不丢;对方落盘之后这边读得到;写同一个键以后落盘的为准;
// 自己还没落盘的写入不因为重读盘上那份就没了。
func TestPluginFileStorageIsSharedWithoutLosingKeys(t *testing.T) {
	f := newStorageFixture(t)
	a, b := f.open(), f.open()
	if storedKeys(t, a) != "" || storedKeys(t, b) != "" {
		t.Fatal("开头是空的")
	}
	mustStore(t, a, "from-a", `"a1"`, 0)
	mustStore(t, b, "from-b", `"b1"`, 0)
	mustStore(t, a, "both", `"a"`, 0)
	mustStore(t, b, "both", `"b"`, 0)
	if got := storedKeys(t, b); got != "both,from-b" {
		t.Errorf("对方没落盘的这边看不到:%s", got)
	}
	a.Flush()
	if got := storedKeys(t, b); got != "both,from-a,from-b" {
		t.Errorf("对方落盘之后这边读得到,自己没落盘的也还在:%s", got)
	}
	if got := storedValue(t, b, "both"); got != `"b"` {
		t.Errorf("自己没落盘的写入盖在盘上那份上面:%s", got)
	}
	b.Flush()
	for name, s := range map[string]*pluginFileStorage{"a": a, "b": b, "新开的": f.open()} {
		if got := storedKeys(t, s); got != "both,from-a,from-b" {
			t.Errorf("%s 看到的键:%s", name, got)
		}
		if got := storedValue(t, s, "both"); got != `"b"` {
			t.Errorf("%s:同一个键以后落盘的为准:%s", name, got)
		}
	}

	// 删除也一样:一边删掉落盘,另一边就读不到了;另一边之后再写,键又回来。
	if existed, _ := a.Delete("from-b"); !existed {
		t.Error("删得掉对方写的键")
	}
	a.Flush()
	if got := storedValue(t, b, "from-b"); got != "<none>" {
		t.Errorf("对方删掉的键这边读不到:%s", got)
	}
	mustStore(t, b, "from-b", `"b2"`, 0)
	if existed, _ := a.Delete("both"); !existed {
		t.Error("删得掉")
	}
	b.Flush()
	a.Flush()
	if got := storedKeys(t, f.open()); got != "from-a,from-b" {
		t.Errorf("最后盘上:%s", got)
	}

	// 各自都以为放得下,合起来超了:后落盘的那一边放不下的写入丢掉、记一行日志,盘上那份不超额度。
	quoted := func(n int) string { return `"` + strings.Repeat("v", n-2) + `"` }
	c, d := f.open(), f.open()
	storedKeys(t, c)
	storedKeys(t, d)
	mustStore(t, c, "big-c", quoted(200000), 0)
	mustStore(t, d, "big-d", quoted(200000), 0)
	mustStore(t, d, "small-d", `1`, 0)
	if existed, _ := d.Delete("from-a"); !existed {
		t.Error("删得掉")
	}
	c.Flush()
	d.Flush()
	if got := storedKeys(t, d); got != "big-c,from-b,small-d" {
		t.Errorf("放不下的那一次丢掉,别的照写:%s", got)
	}
	if !strings.Contains(f.logs(), "storage: 1 write(s) no longer fit the quota next to what another process stored, dropped") {
		t.Errorf("丢掉的写入记一行日志:%q", f.logs())
	}
	final := f.open()
	if got := storedKeys(t, final); got != "big-c,from-b,small-d" || strings.Contains(f.logs(), "unusable") {
		t.Errorf("盘上那份没超额度、读得回来:%s;%s", got, f.logs())
	}
	// 丢掉的那次写入不会在以后腾出地方时自己回来。
	if existed, _ := c.Delete("big-c"); !existed {
		t.Error("删得掉")
	}
	c.Flush()
	mustStore(t, d, "other-d", `2`, 0)
	d.Flush()
	if got := storedKeys(t, f.open()); got != "from-b,other-d,small-d" {
		t.Errorf("丢掉的写入不该回来:%s", got)
	}
	// 腾出地方之后再写就写得进。
	mustStore(t, d, "big-d", quoted(200000), 0)
	d.Flush()
	if got := storedKeys(t, f.open()); got != "big-d,from-b,other-d,small-d" {
		t.Errorf("腾出地方之后:%s", got)
	}
}

// 读的时候发现别的进程把存储写满了:自己那次还没落盘、已经放不下的写入当场丢掉,那个键退回盘上原来的值;
// 之后对方腾出地方,丢掉的写入也不会自己回来。
func TestPluginFileStorageDropsAWriteThatNoLongerFits(t *testing.T) {
	f := newStorageFixture(t)
	quoted := func(n int) string { return `"` + strings.Repeat("v", n-2) + `"` }
	first := f.open()
	mustStore(t, first, "kept", `"old"`, 0)
	first.Flush()
	c, d := f.open(), f.open()
	storedKeys(t, c)
	storedKeys(t, d)
	mustStore(t, c, "big-c", quoted(200000), 0)
	mustStore(t, d, "kept", quoted(200000), 0)
	c.Flush()
	if got := storedValue(t, d, "kept"); got != `"old"` {
		t.Errorf("放不下的那次写入丢掉,键退回盘上原来的值:%.40s", got)
	}
	if !strings.Contains(f.logs(), "storage: 1 write(s) no longer fit the quota") {
		t.Errorf("日志:%q", f.logs())
	}
	if existed, _ := c.Delete("big-c"); !existed {
		t.Error("删得掉")
	}
	c.Flush()
	if got := storedValue(t, d, "kept"); got != `"old"` {
		t.Errorf("对方腾出地方之后,丢掉的写入不该自己回来:%.40s", got)
	}
	mustStore(t, d, "x", `1`, 0)
	d.Flush()
	final := f.open()
	if got := storedKeys(t, final); got != "kept,x" || storedValue(t, final, "kept") != `"old"` {
		t.Errorf("盘上:%s", got)
	}
}

// 真的几个进程同时写:每个进程写自己的一批键,边写边落盘,最后一个键都不少。
func TestPluginFileStorageAcrossProcesses(t *testing.T) {
	f := newStorageFixture(t)
	const perWriter = 120
	var wg sync.WaitGroup
	failures := make(chan string, 4)
	for w := range 3 {
		wg.Go(func() {
			helper := exec.Command(os.Args[0], "-test.run=^TestPluginFileStorageHelperProcess$")
			helper.Env = append(os.Environ(), "LYRIMUSE_TEST_STORAGE_HELPER="+f.path, "LYRIMUSE_TEST_STORAGE_WRITER=w"+strconv.Itoa(w))
			if out, err := helper.CombinedOutput(); err != nil {
				failures <- fmt.Sprintf("写入进程 %d:%v\n%s", w, err, out)
			}
		})
	}
	storageHelperWrite(f.open(), "parent", perWriter)
	wg.Wait()
	close(failures)
	for failure := range failures {
		t.Fatal(failure)
	}
	final := f.open()
	keys, _ := final.Keys()
	if len(keys) != 4*perWriter {
		t.Fatalf("四个进程各写 %d 个键,盘上有 %d 个", perWriter, len(keys))
	}
	for _, writer := range []string{"parent", "w0", "w1", "w2"} {
		for i := range perWriter {
			if got := storedValue(t, final, writer+"-"+strconv.Itoa(i)); got != strconv.Itoa(i) {
				t.Fatalf("%s 的第 %d 个键是 %s", writer, i, got)
			}
		}
	}
	if f.logs() != "" {
		t.Errorf("不该有日志:%s", f.logs())
	}
}

// storageHelperWrite 写 count 个键,每写 7 个落一次盘。
func storageHelperWrite(s *pluginFileStorage, writer string, count int) {
	for i := range count {
		if err := s.Set(writer+"-"+strconv.Itoa(i), json.RawMessage(strconv.Itoa(i)), 0); err != nil {
			panic(err)
		}
		if i%7 == 6 {
			s.Flush()
		}
	}
	s.Flush()
}

// 不是一条用例:TestPluginFileStorageAcrossProcesses 把测试二进制另起几份,各往同一个存储文件里写自己的一批键。
func TestPluginFileStorageHelperProcess(t *testing.T) {
	path := os.Getenv("LYRIMUSE_TEST_STORAGE_HELPER")
	if path == "" {
		t.Skip("只在被另一条用例拉起时运行")
	}
	storageHelperWrite(newPluginFileStorage(path, "helper", t.Logf), os.Getenv("LYRIMUSE_TEST_STORAGE_WRITER"), 120)
}

// 从没写过存储的插件,目录里不多出任何文件(存储文件、锁文件都没有);读也不留痕迹。
func TestPluginFileStorageLeavesNoTraceUntilWritten(t *testing.T) {
	f := newStorageFixture(t)
	s := f.open()
	s.Flush()
	storedKeys(t, s)
	storedValue(t, s, "k")
	if existed, _ := s.Delete("k"); existed {
		t.Error("没有的键")
	}
	s.Flush()
	if got := f.files(); !slices.Equal(got, []string{pluginScriptFileName}) {
		t.Fatalf("没写过存储时目录里不该多出东西:%v", got)
	}
	mustStore(t, s, "k", `1`, 0)
	s.Flush()
	if got := f.files(); !slices.Equal(got, []string{pluginScriptFileName, pluginStorageFileName, pluginStorageFileName + ".lock"}) {
		t.Fatalf("写过之后:%v", got)
	}
}

// 插件正在被删(plugin.js 已经没了,或者整个目录没了):没落盘的写入不再落盘,不把删掉的目录又填上。
func TestPluginFileStorageDoesNotRefillARemovedPlugin(t *testing.T) {
	f := newStorageFixture(t)
	s := f.open()
	mustStore(t, s, "kept", `1`, 0)
	s.Flush()
	mustStore(t, s, "late", `2`, 0)
	saved := f.disk()
	script := filepath.Join(f.dir, pluginScriptFileName)
	if err := os.Remove(script); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(f.path + ".lock"); err != nil {
		t.Fatal(err)
	}
	s.Flush()
	if got := f.files(); !slices.Equal(got, []string{pluginStorageFileName}) || f.disk() != saved {
		t.Fatalf("plugin.js 没了之后不该再写:%v", got)
	}
	// 插件又装回来:没落成盘的那次写入已经丢了,读到的是盘上那份。
	if err := os.WriteFile(script, []byte("// fixture\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if got := storedKeys(t, s); got != "kept" {
		t.Errorf("装回来之后读到的是盘上那份:%s", got)
	}

	mustStore(t, s, "later", `3`, 0)
	if err := os.RemoveAll(f.dir); err != nil {
		t.Fatal(err)
	}
	s.Flush()
	if _, err := os.Stat(f.dir); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("目录没了之后不该被建回来:%v", err)
	}
	if got := storedKeys(t, s); got != "" || f.logs() != "" {
		t.Errorf("目录没了之后是空存储、不报错:%s;%s", got, f.logs())
	}
}

// 存储文件里的值照原样存取:宿主不重排、不转义,所以额度里一个值占多少字节,落盘前后是同一个数。
func TestPluginStorageFileKeepsValueBytes(t *testing.T) {
	now := time.Now()
	entries := map[string]pluginStoredValue{
		"html":  {value: json.RawMessage(`"<script>&amp;</script>"`)},
		"space": {value: json.RawMessage(`{ "a" : [ 1 , 2 ] }`)},
		"uni":   {value: json.RawMessage(`"\u00e9` + "é\u2028" + `"`), expires: now.Add(time.Hour).Truncate(time.Millisecond)},
	}
	decoded, ok := decodePluginStorageFile(encodePluginStorageFile(entries), now)
	if !ok || len(decoded) != len(entries) {
		t.Fatalf("写出去的读不回来:%v", decoded)
	}
	for key, want := range entries {
		got := decoded[key]
		if !bytes.Equal(got.value, want.value) || !got.expires.Equal(want.expires) {
			t.Errorf("%s:%s(到期 %v),期望 %s(到期 %v)", key, got.value, got.expires, want.value, want.expires)
		}
	}
	if pluginStorageUsed(decoded) != pluginStorageUsed(entries) {
		t.Errorf("落盘前后占的额度该一样:%d / %d", pluginStorageUsed(decoded), pluginStorageUsed(entries))
	}
}

// 经总管加载的插件,存储接在插件目录里它自己的 storage.json 上:脚本写的东西隔一会儿落盘;进程退出、插件停用、
// 引擎退出时当场落盘;停用不删文件,再开读得回来;总开关关着时不读不写。
func TestLyricPluginsKeepTheirStorageOnDisk(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var seen []string
		mp := newManagedPlugins(t, sourceScript{call: func(p *rpcPeer, request map[string]any) {
			call := rpcCallID(request)
			got := p.ask("host/storage.get", map[string]any{"call": call, "key": "visits"})
			seen = append(seen, string(mustJSON(got["result"])))
			p.ask("host/storage.set", map[string]any{"call": call, "key": "visits", "value": len(seen)})
			p.reply(request, map[string]any{"items": []any{}})
		}})
		const id = "org.example.stored"
		pluginFixture{id: id, manifest: map[string]any{"requery": "self"}}.install(t, mp.root, "")
		dir := filepath.Join(mp.root, id)
		path := filepath.Join(dir, pluginStorageFileName)
		disk := func() string {
			raw, err := os.ReadFile(path)
			if err != nil && !errors.Is(err, os.ErrNotExist) {
				t.Fatal(err)
			}
			return string(raw)
		}
		saved := func(n int) string {
			return `{"version":1,"entries":{"visits":{"value":` + strconv.Itoa(n) + `}}}` + "\n"
		}
		mp.switchOn(id)
		mp.manager.reconcile()
		if got := mp.manager.loaded[id].storage.path; got != path {
			t.Fatalf("存储文件该在插件自己的目录里:%s", got)
		}

		// 脚本写了之后不当场落盘,隔 pluginStorageFlushDelay 落一次。
		askPlugin("plugin:" + id)
		synctest.Wait()
		if disk() != "" {
			t.Fatalf("刚写完不该已经落盘:%s", disk())
		}
		time.Sleep(pluginStorageFlushDelay)
		synctest.Wait()
		if disk() != saved(1) {
			t.Fatalf("隔一会儿落盘:%q", disk())
		}
		// 进程退出时当场落盘,不等那一会儿。
		askPlugin("plugin:" + id)
		synctest.Wait()
		mp.hosts.handle(0).die(0)
		synctest.Wait()
		if disk() != saved(2) {
			t.Fatalf("进程退出时落盘:%q", disk())
		}
		// 停用时当场落盘;文件留着。
		askPlugin("plugin:" + id)
		synctest.Wait()
		mp.switchOn()
		mp.manager.reconcile()
		if len(registeredPlugins()) != 0 || disk() != saved(3) {
			t.Fatalf("停用时落盘、停用不删存储:%q", disk())
		}
		// 再开:读得回来。引擎退出时当场落盘。
		mp.switchOn(id)
		mp.manager.reconcile()
		askPlugin("plugin:" + id)
		synctest.Wait()
		mp.manager.shutDown()
		if disk() != saved(4) {
			t.Fatalf("引擎退出时落盘:%q", disk())
		}
		if want := []string{`{"found":false}`, `{"found":true,"value":1}`, `{"found":true,"value":2}`, `{"found":true,"value":3}`}; !slices.Equal(seen, want) {
			t.Errorf("脚本每次读到的:%v", seen)
		}

		// 总开关关着:插件自己的开关开着也不读不写它的存储。
		before, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.Remove(path + ".lock"); err != nil {
			t.Fatal(err)
		}
		mp.settings.Store(&lyricPluginSettings{Enabled: false, On: pluginsOn(id)})
		mp.manager.reconcile()
		time.Sleep(time.Hour)
		synctest.Wait()
		after, err := os.Stat(path)
		if err != nil || !os.SameFile(before, after) || !after.ModTime().Equal(before.ModTime()) || len(mp.manager.loaded) != 0 {
			t.Errorf("总开关关着时不该动存储文件:%v", err)
		}
		entries, _ := os.ReadDir(dir)
		if len(entries) != 3 {
			t.Errorf("插件目录里只该有 plugin.js、meta.json、storage.json:%v", entries)
		}
	})
}
