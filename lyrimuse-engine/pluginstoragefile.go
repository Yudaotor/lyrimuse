package main

import (
	"bytes"
	"cmp"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"sync"
	"time"
)

// 插件存储落盘:一个装着的插件一份 plugins/<id>/storage.json,由引擎读写,plugin-host 碰不到。
//
// 几个引擎进程(常驻的、手动搜索和设置页测试的子进程)会同时读写同一个插件的存储,各持一份 pluginFileStorage。
// 每一份记着「盘上那份 + 自己还没落盘的写入」:
//   - 读写之前看到文件变了(别的进程写过)就重读,再把自己还没落盘的写入照先后叠上去;
//   - 写入先攒着,隔 pluginStorageFlushDelay 落一次盘;进程结束、插件收掉时由调用方 Flush;
//   - 落盘在文件锁里做:重读盘上那份、叠上自己的写入、写临时文件再改名。两个进程各写各的键谁都不丢,
//     写同一个键的以后落盘的为准。
//
// 额度按「盘上那份 + 自己的写入」算。叠的时候放不下的写入(别的进程同时也写满了)丢掉、记一行日志,
// 所以盘上那份任何时刻都不超额度。见 09 章决策 410。

const (
	// pluginStorageFileName:插件目录里存储文件的名字。
	pluginStorageFileName = "storage.json"
	// pluginStorageCorruptSuffix:读不了的存储文件改成这个后缀留底(只留最近的一份)。
	pluginStorageCorruptSuffix = ".corrupt"
	// pluginStorageFlushDelay:头一次没落盘的写入之后隔多久落盘。
	pluginStorageFlushDelay = 2 * time.Second
	// pluginStorageFileVersion:存储文件的格式版本。
	pluginStorageFileVersion = 1
	// pluginStorageMaxFileBytes:存储文件比这还大就不读、按坏文件处理。额度以内的内容写出来最大约 8 MB
	// (键转义后最多 6 倍,每个键另有约 50 字节的外壳)。
	pluginStorageMaxFileBytes = 16 << 20
)

// pluginStorageOp 是一次还没落盘的写入:写一个键,或者删一个键。seq 是它在这个进程里的先后。
type pluginStorageOp struct {
	seq    uint64
	remove bool
	entry  pluginStoredValue
}

// pluginStorageStamp 是上一次读或写时存储文件的样子,拿来看它之后变没变。
type pluginStorageStamp struct {
	exists  bool
	modTime time.Time
	size    int64
}

func pluginStorageStampOf(path string) pluginStorageStamp {
	st, err := os.Lstat(path)
	if err != nil {
		return pluginStorageStamp{}
	}
	return pluginStorageStamp{exists: true, modTime: st.ModTime(), size: st.Size()}
}

func (a pluginStorageStamp) same(b pluginStorageStamp) bool {
	return a.exists == b.exists && a.size == b.size && a.modTime.Equal(b.modTime)
}

// pluginFileStorage 是落盘的 pluginStorage。
type pluginFileStorage struct {
	// path:存储文件;source:插件的源名,只进日志。
	path, source string
	logf         func(format string, args ...any)
	flushDelay   time.Duration
	// write:把一份内容原子地写到 path。写成一栏只为单测可换。
	write func(path string, data []byte) error

	mu sync.Mutex
	// loaded:读过盘了。头一次读写才读,从没用过存储的插件不碰文件。
	loaded bool
	// entries:盘上那份叠上 pending 之后的样子。
	entries map[string]pluginStoredValue
	// pending:还没落盘的写入,一个键只留最近的那一次。
	pending map[string]pluginStorageOp
	nextSeq uint64
	stamp   pluginStorageStamp
	timer   *time.Timer
}

func newPluginFileStorage(path, source string, logf func(format string, args ...any)) *pluginFileStorage {
	return &pluginFileStorage{
		path: path, source: source, logf: logf, flushDelay: pluginStorageFlushDelay,
		write: writeFileAtomicUnlogged, entries: map[string]pluginStoredValue{}, pending: map[string]pluginStorageOp{},
	}
}

// pluginStorageUsed:这些条目占了多少额度(全部键加值的字节数)。
func pluginStorageUsed(entries map[string]pluginStoredValue) int {
	total := 0
	for k, e := range entries {
		total += len(k) + len(e.value)
	}
	return total
}

func pluginStoragePrune(entries map[string]pluginStoredValue, now time.Time) {
	for k, e := range entries {
		if !e.expires.IsZero() && !now.Before(e.expires) {
			delete(entries, k)
		}
	}
}

// encodePluginStorageFile 把条目写成存储文件的内容:键按字节序,值原样(不重排、不转义),过期时刻是 unix 毫秒。
func encodePluginStorageFile(entries map[string]pluginStoredValue) []byte {
	keys := make([]string, 0, len(entries))
	for k := range entries {
		keys = append(keys, k)
	}
	slices.Sort(keys)
	var b bytes.Buffer
	b.WriteString(`{"version":` + strconv.Itoa(pluginStorageFileVersion) + `,"entries":{`)
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	for i, k := range keys {
		if i > 0 {
			b.WriteByte(',')
		}
		_ = enc.Encode(k)
		b.Truncate(b.Len() - 1)
		b.WriteString(`:{"value":`)
		b.Write(entries[k].value)
		if expires := entries[k].expires; !expires.IsZero() {
			b.WriteString(`,"expiresAt":` + strconv.FormatInt(expires.UnixMilli(), 10))
		}
		b.WriteByte('}')
	}
	b.WriteString("}}\n")
	return b.Bytes()
}

// decodePluginStorageFile 解存储文件,交回的条目里已经去掉过期的。不是合法 JSON、形状不对、键不合规、
// 没过期的条目合计超过额度,都算坏文件(ok 为 false)。
func decodePluginStorageFile(data []byte, now time.Time) (entries map[string]pluginStoredValue, ok bool) {
	var file struct {
		Version int `json:"version"`
		Entries map[string]struct {
			Value     json.RawMessage `json:"value"`
			ExpiresAt int64           `json:"expiresAt"`
		} `json:"entries"`
	}
	if json.Unmarshal(data, &file) != nil || file.Version != pluginStorageFileVersion || file.Entries == nil {
		return nil, false
	}
	entries = make(map[string]pluginStoredValue, len(file.Entries))
	for k, e := range file.Entries {
		if k == "" || len(k) > pluginMaxStorageKeyBytes || len(e.Value) == 0 || e.ExpiresAt < 0 {
			return nil, false
		}
		entry := pluginStoredValue{value: e.Value}
		if e.ExpiresAt > 0 {
			entry.expires = time.UnixMilli(e.ExpiresAt)
		}
		entries[k] = entry
	}
	pluginStoragePrune(entries, now)
	if pluginStorageUsed(entries) > pluginStorageQuotaBytes {
		return nil, false
	}
	return entries, true
}

// readDisk 读盘上那份。文件不在是空存储;在却用不了的(不是普通文件、太大、读不出、内容坏了)bad 为 true,
// 同样按空存储交回。
func (s *pluginFileStorage) readDisk(now time.Time) (entries map[string]pluginStoredValue, bad bool) {
	st, err := os.Lstat(s.path)
	if err != nil {
		return map[string]pluginStoredValue{}, false
	}
	if !st.Mode().IsRegular() || st.Size() > pluginStorageMaxFileBytes {
		return map[string]pluginStoredValue{}, true
	}
	data, err := os.ReadFile(s.path)
	if err != nil {
		return map[string]pluginStoredValue{}, !errors.Is(err, os.ErrNotExist)
	}
	if entries, ok := decodePluginStorageFile(data, now); ok {
		return entries, false
	}
	return map[string]pluginStoredValue{}, true
}

// readDiskSettingAside 读盘上那份;用不了的文件改名留底,之后按空存储起。只许在持着文件锁时调:
// 不在锁里的话,别的进程刚换上的好文件可能被改走。
func (s *pluginFileStorage) readDiskSettingAside(now time.Time) map[string]pluginStoredValue {
	entries, bad := s.readDisk(now)
	if !bad {
		return entries
	}
	kept := s.path + pluginStorageCorruptSuffix
	if err := os.Rename(s.path, kept); err != nil {
		s.logf("lyrics: %s storage file is unusable and could not be set aside, starting empty: %v", s.source, err)
		return entries
	}
	s.logf("lyrics: %s storage file is unusable, starting empty (kept as %s)", s.source, filepath.Base(kept))
	return entries
}

// overlayLocked 把还没落盘的写入叠到 base 上,s.entries 换成叠完的样子。已经过期的写入当成删掉这个键。
// 叠完超过额度(base 是别的进程刚写满的那份时才会这样)就丢掉几次写入、那几个键退回 base 里的样子,
// 先丢腾得出最多地方的,丢到放得下为止。调用方持着 s.mu。
func (s *pluginFileStorage) overlayLocked(base map[string]pluginStoredValue, now time.Time) {
	type written struct {
		key    string
		seq    uint64
		had    bool
		before pluginStoredValue
		// saves:丢掉这次写入能腾出多少字节。
		saves int
	}
	used := pluginStorageUsed(base)
	var writes []written
	for k, op := range s.pending {
		if !op.remove && !op.entry.expires.IsZero() && !now.Before(op.entry.expires) {
			op = pluginStorageOp{seq: op.seq, remove: true}
			s.pending[k] = op
		}
		before, had := base[k]
		was := 0
		if had {
			was = len(k) + len(before.value)
		}
		if op.remove {
			delete(base, k)
			used -= was
			continue
		}
		base[k] = op.entry
		size := len(k) + len(op.entry.value)
		used += size - was
		writes = append(writes, written{key: k, seq: op.seq, had: had, before: before, saves: size - was})
	}
	if used > pluginStorageQuotaBytes {
		slices.SortFunc(writes, func(a, b written) int {
			return cmp.Or(cmp.Compare(b.saves, a.saves), cmp.Compare(b.seq, a.seq))
		})
		dropped := 0
		for _, w := range writes {
			if used <= pluginStorageQuotaBytes || w.saves <= 0 {
				break
			}
			if w.had {
				base[w.key] = w.before
			} else {
				delete(base, w.key)
			}
			used -= w.saves
			delete(s.pending, w.key)
			dropped++
		}
		s.logf("lyrics: %s storage: %d write(s) no longer fit the quota next to what another process stored, dropped", s.source, dropped)
	}
	s.entries = base
}

// refreshLocked 让 s.entries 是此刻该看到的样子:头一次用、或者文件在上一次读写之后变了,就重读盘上那份再叠上
// 自己的写入;然后清掉过期的键。调用方持着 s.mu。
func (s *pluginFileStorage) refreshLocked(now time.Time) {
	if stamp := pluginStorageStampOf(s.path); !s.loaded || !stamp.same(s.stamp) {
		disk, bad := s.readDisk(now)
		if bad {
			unlock := exclusiveFileLock(s.path)
			disk = s.readDiskSettingAside(now)
			stamp = pluginStorageStampOf(s.path)
			unlock()
		}
		s.overlayLocked(disk, now)
		s.loaded, s.stamp = true, stamp
	}
	pluginStoragePrune(s.entries, now)
}

// noteWriteLocked 记下一次还没落盘的写入,没有定时器在等时挂上落盘的定时器。调用方持着 s.mu。
func (s *pluginFileStorage) noteWriteLocked(key string, op pluginStorageOp) {
	s.nextSeq++
	op.seq = s.nextSeq
	s.pending[key] = op
	if s.timer == nil {
		s.timer = time.AfterFunc(s.flushDelay, s.Flush)
	}
}

func (s *pluginFileStorage) Get(key string) (json.RawMessage, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.refreshLocked(time.Now())
	e, ok := s.entries[key]
	return e.value, ok, nil
}

func (s *pluginFileStorage) Set(key string, value json.RawMessage, ttl time.Duration) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := time.Now()
	s.refreshLocked(now)
	total := len(key) + len(value)
	for k, e := range s.entries {
		if k != key {
			total += len(k) + len(e.value)
		}
	}
	if total > pluginStorageQuotaBytes {
		return errPluginStorageQuota
	}
	e := pluginStoredValue{value: slices.Clone(value)}
	if ttl > 0 {
		e.expires = now.Add(ttl)
	}
	s.entries[key] = e
	s.noteWriteLocked(key, pluginStorageOp{entry: e})
	return nil
}

func (s *pluginFileStorage) Delete(key string) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.refreshLocked(time.Now())
	if _, ok := s.entries[key]; !ok {
		return false, nil
	}
	delete(s.entries, key)
	s.noteWriteLocked(key, pluginStorageOp{remove: true})
	return true, nil
}

func (s *pluginFileStorage) Keys() ([]string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.refreshLocked(time.Now())
	keys := make([]string, 0, len(s.entries))
	for k := range s.entries {
		keys = append(keys, k)
	}
	slices.Sort(keys)
	return keys, nil
}

// Flush 把还没落盘的写入落盘;没有就什么都不做(不读文件、不建锁文件)。写不成时旧文件原样留着,这些写入
// 留到下一次再试。插件目录里已经没有 plugin.js(插件正在被删)时不写,免得把删到一半的目录又填上。
func (s *pluginFileStorage) Flush() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.timer != nil {
		s.timer.Stop()
		s.timer = nil
	}
	if len(s.pending) == 0 {
		return
	}
	if _, err := os.Lstat(filepath.Join(filepath.Dir(s.path), pluginScriptFileName)); err != nil {
		clear(s.pending)
		s.loaded = false
		return
	}
	unlock := exclusiveFileLock(s.path)
	defer unlock()
	now := time.Now()
	s.overlayLocked(s.readDiskSettingAside(now), now)
	s.loaded = true
	err := s.write(s.path, encodePluginStorageFile(s.entries))
	s.stamp = pluginStorageStampOf(s.path)
	if err != nil {
		s.logf("lyrics: %s storage could not be saved, keeping the previous file: %v", s.source, err)
		return
	}
	clear(s.pending)
}
