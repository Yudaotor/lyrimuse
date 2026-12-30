package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// 歌曲实体表的落盘与后台重建(阶段 0:只建表、只出报告,不改任何写法的歌词与设置)。
//
// 两个文件都是派生数据,丢了、坏了、版本对不上就下一次重建:
//   - `lyrimuse-song-entities.json`:实体表。每首歌的写法、共享组、各种 id、时长两端、证据边,被否决的合并,重定向。
//   - `lyrimuse-song-entity-report.txt`:诊断报告(songEntityReport.writeText),随 App 的诊断包一起导出。
//
// 启动后 songEntityBuildDelay 建第一次(避开启动迁移、ISRC 补扫),之后每 songEntityRebuildInterval 一次。持锁只复制缓存,
// 摘字段、读解析决策、建表都在锁外。开关(features().SongEntityShadow)关着时两个文件都删掉。每次建完接着按阶段 3 的开关
// 同步歌词或者把同步过的恢复回去;第一次建完之后,那个开关一翻面也立刻这样做一次(songentityshare.go)。
//
// 实体 id 延续(songEntityIDs):种子先取各写法条目上的 `song`,没有的再取上一份实体表;每个实体取跟种子共有写法最多的
// id。建完把变了的 `song` 写回条目、同步落盘(待落盘小文件,攒满了整份落盘,见 saveSongEntityIDs),之后才写实体表:哪一步之间
// 被杀,下次都接得上(18 章决策 8)。
// 用户拆开过的写法对记在 `lyrimuse-song-entity-user.json`(user_splits),写在 songentityuser.go;实体表重建、删除都不碰它。
// 拆开、恢复合并之后马上重建一次(songEntityRebuildNow);名字 / 录音补扫补到证据之后攒 songEntityEvidenceDelay 重建一次
// (songEntityEvidence)。两次全量建表之间,缓存落盘几秒后增量重算变了的写法所在的那一块(songEntityCacheSaved,见
// songentityincremental.go),实体表攒 songEntityTableWriteDelay 才写盘。实体表 4.8 MB 整份重写,预取一张专辑时增量重算
// 几秒一次、补扫每补到一条就全量建一次,当场写的话半小时重写二三十次(15 章决策 40)。

const (
	songEntityTableVersion = 1

	songEntityRebuildInterval = 24 * time.Hour
)

var (
	// songEntityBuildDelay:启动后隔多久建第一次。
	songEntityBuildDelay = 4 * time.Minute
	// songEntityTableWriteDelay:增量重算之后实体表最多攒多久才写盘。内存里的状态(songEntityLive)当场就是新的,同步歌词照常
	// 接着跑;盘上这份只有 App「其它写法」面板读证据边、全量建表读它当种子(先用还没写盘的那份)。退出前写掉
	// (flushSongEntityTable)。
	songEntityTableWriteDelay = time.Minute
	// songEntityEvidenceDelay:补扫补到证据之后最多攒多久才全量建表,几个补扫前后脚补到的并成一次。
	songEntityEvidenceDelay = 2 * time.Minute
	// songEntityTableUnsaved:增量重算改过、还没写盘的实体表。持 songEntityRebuildMu 读写。
	songEntityTableUnsaved *songEntityTableFile
	// songEntityEvidence:补扫补到了证据,请常驻循环攒一会儿再全量建表(requestSongEntityEvidenceRebuild 发)。只缓冲一个。
	songEntityEvidence = make(chan struct{}, 1)
)

// requestSongEntityEvidenceRebuild:名字 / 录音补扫补到证据之后调。
func requestSongEntityEvidenceRebuild() {
	select {
	case songEntityEvidence <- struct{}{}:
	default:
	}
}

// songEntityTableFile 是实体表文件的形状。
type songEntityTableFile struct {
	Version   int                         `json:"version"`
	BuiltAt   int64                       `json:"built_at"`
	Songs     map[string]songEntityRecord `json:"songs"`
	Vetoed    []songVetoRecord            `json:"vetoed,omitempty"`
	Redirects map[string]string           `json:"redirects,omitempty"`
}

// songEntityRecord:一首歌。Share 跟 Variants 逐条对齐,是共享组编号(跨重建延续,不一定连续,见 songShareNumbers);全在一组时省略。
// 写出来的 JSON 是 songEntityRecordFile 的样子。
type songEntityRecord struct {
	Created  int64
	Variants []string
	Share    []int
	// more:id、时长、证据边,songEntityMore 编好的 JSON 去掉两头的花括号再缩写(songEntityMoreWords)。它们只在写盘和
	// 少数几条重算时用,拆开放着三万首的库要多占十几 MB。
	more string
}

// songEntityMoreWords:more 里反复出现的片段,各换成一个控制字符(第 i 个换成 i+1)。JSON 里的控制字符一律写成转义,
// 不会撞上。只在内存里这么存,写盘照旧是完整的 JSON;排在前面的先匹配。
var songEntityMoreWords = []string{
	`","level":"verified"}],"`, `","level":"searched"}],"`, `","level":"player"}],"`,
	`","level":"verified"}]}`, `","level":"searched"}]}`, `","level":"player"}]}`,
	`","level":"verified"},{"id":"`, `","level":"searched"},{"id":"`, `","level":"player"},{"id":"`,
	`"ids":{"`, `apple_song":[{"id":"`, `isrc":[{"id":"`, `netease_song":[{"id":"`, `qq_song":[{"id":"`, `apple_song_player":[{"id":"`,
	`,"duration_secs":[`, `],"evidence":[{"kind":"`, `"},{"kind":"`, `","a":"`, `","b":"`, `","value":"`, `","count_only":true`,
}

var songEntityMoreShort, songEntityMoreFull = func() (*strings.Replacer, *strings.Replacer) {
	var short, full []string
	for i, w := range songEntityMoreWords {
		c := string(rune(i + 1))
		short, full = append(short, w, c), append(full, c, w)
	}
	return strings.NewReplacer(short...), strings.NewReplacer(full...)
}()

type songEntityMore struct {
	IDs          songEntityIDSet  `json:"ids,omitempty"`
	DurationSecs []float64        `json:"duration_secs,omitempty"` // 已知时长的两端
	Evidence     []songEdgeRecord `json:"evidence,omitempty"`
}

type songEntityRecordFile struct {
	Created  int64    `json:"created"`
	Variants []string `json:"variants"`
	Share    []int    `json:"share,omitempty"`
	songEntityMore
}

func (m songEntityMore) encode() (string, error) {
	b, err := json.Marshal(m)
	if err != nil {
		return "", err
	}
	return songEntityMoreShort.Replace(string(b[1 : len(b)-1])), nil
}

func (r songEntityRecord) details() (m songEntityMore) {
	if r.more != "" {
		_ = json.Unmarshal([]byte("{"+songEntityMoreFull.Replace(r.more)+"}"), &m) // encode 写的,解得开
	}
	return m
}

func (r songEntityRecord) MarshalJSON() ([]byte, error) {
	b, err := json.Marshal(songEntityRecordFile{Created: r.Created, Variants: r.Variants, Share: r.Share})
	if err != nil || r.more == "" {
		return b, err
	}
	return append(append(append(b[:len(b)-1], ','), songEntityMoreFull.Replace(r.more)...), '}'), nil
}

func (r *songEntityRecord) UnmarshalJSON(data []byte) error {
	var f songEntityRecordFile
	if err := json.Unmarshal(data, &f); err != nil {
		return err
	}
	more, err := f.songEntityMore.encode()
	if err != nil {
		return err
	}
	*r = songEntityRecord{Created: f.Created, Variants: f.Variants, Share: f.Share, more: more}
	return nil
}

type songIDRecord struct {
	ID    string `json:"id"`
	Level string `json:"level"`
}

type songEdgeRecord struct {
	Kind      string `json:"kind"`
	A         string `json:"a"`
	B         string `json:"b"`
	Value     string `json:"value,omitempty"`
	CountOnly bool   `json:"count_only,omitempty"`
}

// songVetoRecord:一次被否决的合并:哪种否决(Reason)挡下了哪条边(Kind、A、B),因为哪一对写法(X、Y)。
type songVetoRecord struct {
	Reason string `json:"reason"`
	Kind   string `json:"kind"`
	A      string `json:"a"`
	B      string `json:"b"`
	X      string `json:"x"`
	Y      string `json:"y"`
}

// songEntityUserFile 是用户判断文件里这里读的那几个键。
type songEntityUserFile struct {
	Version    int        `json:"version"`
	UserSplits [][]string `json:"user_splits,omitempty"` // 每项一对写法键
}

func songEntityTablePath() string  { return configFilePath(clientName + "-song-entities.json") }
func songEntityReportPath() string { return configFilePath(clientName + "-song-entity-report.txt") }
func songEntityUserPath() string   { return configFilePath(clientName + "-song-entity-user.json") }

// startSongEntityShadow 由 poller 单开一个 goroutine,ctx 取消时退出。
func startSongEntityShadow(ctx context.Context) {
	timer := newWallTimer(songEntityBuildDelay)
	defer timer.Stop()
	check := newCadence(songShareCheckInterval)
	defer check.Stop()
	started, sharing := false, false
	var update <-chan time.Time     // 缓存落盘之后攒几秒,到点增量重算一次
	var tableWrite <-chan time.Time // 增量重算之后攒着,到点写实体表
	var evidenceAt <-chan time.Time // 补扫补到证据之后攒着,到点全量建表
	var lifted <-chan struct{}      // 有因为低电量模式没做的(songEntityHeld),在等它关掉
	for {
		if lifted == nil && songEntityHeld.Load() {
			lifted = lowPower.lifted()
		}
		rebuild, evidence := false, false
		select {
		case <-ctx.Done():
			flushSongEntityTable()
			return
		case <-tableWrite:
			tableWrite = nil
			flushSongEntityTable()
			continue
		case <-songEntityEvidence:
			if evidenceAt == nil {
				evidenceAt = time.After(songEntityEvidenceDelay)
			}
			continue
		case <-evidenceAt:
			evidenceAt = nil
			if !features().SongEntityShadow {
				continue
			}
			if songEntityHoldForLowPower() {
				continue
			}
			// 每次建表之后都按开关同步一轮(建出来的组可能变了);开关关着时这里不做恢复,交给每分钟看开关那一步。
			if b := rebuildSongEntityTableForEvidence(time.Now()); b != nil && songEntitySharing() {
				sharing = songEntityShareStep(ctx, b)
			}
			releaseSpareMemory()
			continue
		case <-songEntityCacheSaved:
			if update == nil {
				update = time.After(songEntityUpdateDelay)
			}
			continue
		case <-update:
			update = nil
			if !features().SongEntityShadow {
				continue
			}
			b, full := updateSongEntityTable(time.Now())
			if b != nil && tableWrite == nil {
				tableWrite = time.After(songEntityTableWriteDelay)
			}
			if full && songEntityHoldForLowPower() {
				continue
			}
			if full {
				b = rebuildSongEntityTableWith(time.Now(), evidenceAt == nil)
				evidenceAt = nil
			}
			if b != nil && songEntitySharing() {
				sharing = songEntityShareStep(ctx, b)
			}
			if full {
				b = nil
				releaseSpareMemory()
			}
			continue
		case <-timer.C:
			if !timer.Due(time.Now()) {
				continue
			}
			timer.Reset(songEntityRebuildInterval)
			if songEntityHoldForLowPower() {
				// 建表先压着,「共用歌词」的开关从这一刻起照看:这时关掉它,同步过的照样当场恢复。
				started, sharing = true, songEntityShareStep(ctx, nil)
				continue
			}
			started, rebuild = true, true
		case <-check.C:
			if !started || songEntitySharing() == sharing {
				continue
			}
			rebuild = songEntitySharing()
		case <-songEntityRebuildNow:
			rebuild, evidence = true, true
		case <-lifted:
			lifted = nil
			if lowPower.on() || !songEntityHeld.CompareAndSwap(true, false) {
				continue
			}
			started, rebuild, evidence = true, true, true
		}
		if rebuild && evidenceAt != nil {
			// 补扫补到的证据已经写好,这一次建表读得到:攒着的那次并进来(跟它一样不对比),不再另建一次。
			evidence, evidenceAt = true, nil
		}
		var b *songEntityBuild
		if rebuild {
			if features().SongEntityShadow {
				b = rebuildSongEntityTableWith(time.Now(), !evidence)
			} else {
				removeSongEntityFiles()
			}
		}
		sharing = songEntityShareStep(ctx, b)
		if rebuild {
			b = nil
			releaseSpareMemory()
		}
	}
}

// songEntityHeld:有自己到点的全量建表(几万条要十几秒 CPU)、或者到了该重搜时候的共享组,因为低电量模式没做。关掉后常驻循环
// 建一次表、接着搜(搜过的组不重搜)。这几步跑在常驻循环里,不能停在里面等:用户拆开、恢复合并要它马上重建,那一次照做;
// 有改动时的增量重算只算改到的那几首,也照做。见 lowpower.go。
var songEntityHeld atomic.Bool

// songEntityHoldForLowPower:低电量模式开着时记下 songEntityHeld、返回 true(这一步先不做)。
func songEntityHoldForLowPower() bool {
	if !lowPower.on() {
		return false
	}
	songEntityHeld.Store(true)
	return true
}

// songEntityShareStep:建完表(b 为 nil 时是没建)之后按阶段 3 的开关同步一轮,或者把同步过的恢复回去,返回按哪种做的。
func songEntityShareStep(ctx context.Context, b *songEntityBuild) bool {
	if !songEntitySharing() {
		revertSongEntityShare()
		return false
	}
	if b != nil {
		runSongEntitySharePass(ctx, b)
	}
	return true
}

// songEntityRebuildMu:每天那一次和名字补扫之后那一次(startAppleNamesSweep)不同时跑,免得两份结果互相覆盖。
var songEntityRebuildMu sync.Mutex

// rebuildSongEntityTable 全量建一次实体表,写实体表和报告两个文件,返回这次建出来的(写实体表失败时为 nil)。建完的状态
// 留给增量重算(songEntityLive);之前有增量维护的那份时跟它对一遍,不一样的写法记一行日志。
func rebuildSongEntityTable(now time.Time) *songEntityBuild {
	return rebuildSongEntityTableWith(now, true)
}

// rebuildSongEntityTableForEvidence:补扫补到了新证据、用户拆开或恢复合并之后的全量建表。这些输入不在增量的指纹里,建出来
// 跟增量维护的那份不一样是预期的,不对比(对比那行日志只留给定时建表,用来发现增量算错)。
func rebuildSongEntityTableForEvidence(now time.Time) *songEntityBuild {
	return rebuildSongEntityTableWith(now, false)
}

func rebuildSongEntityTableWith(now time.Time, compare bool) *songEntityBuild {
	songEntityRebuildMu.Lock()
	defer songEntityRebuildMu.Unlock()
	start := time.Now()
	src, err := songEntityLiveSource(songEntityPrepare())
	if err != nil {
		slog.Error("song entities: not rebuilding", "err", err)
		return nil
	}
	// 上一份状态、上一份实体表、这次建的都有几十 MB:不再用的先放掉,上一份实体表等写法和证据边算完再读。
	var prev *songEntityTableFile
	if songEntityLive != nil && compare && songEntityLivePath == songEntityTablePath() {
		prev = songEntityLive.table
	}
	songEntityLive = nil
	b := src.build()
	for i := range b.variants {
		b.variants[i].releaseLyricsEvidence()
	}
	releaseSpareMemory()
	seed := songEntityTableUnsaved
	songEntityTableUnsaved = nil
	if seed == nil {
		seed = readSongEntityTableSeed(songEntityTablePath())
	}
	table := b.table(seed, songEntitySongs(src.cache), now)
	seed = nil
	st := newSongEntityState(table, b.variants, src)
	if keys := writeBackSongEntityIDs(table, src.cache); len(keys) > 0 {
		saveSongEntityIDs(keys)
		slog.Info("song entities: wrote song ids", "variants", len(keys))
	}
	// 实体表写不成时这次建出来的状态照样留给增量重算,实体表攒着等下一次写(flushSongEntityTable、下一次全量建表拿它当种子):
	// 不留的话增量重算到下一次全量建表(最长 24 小时)之前都不做。这次不出报告、不同步。
	keep := func() {
		songEntityTableUnsaved = table
		songEntityLive, songEntityLivePath = st, songEntityTablePath()
	}
	if err := writeSongEntityTableIfChanged(table); err != nil {
		slog.Error("song entities: write table", "err", err)
		keep()
		return nil
	}
	var report bytes.Buffer
	r := b.report()
	r.writeText(&report, 0)
	if old, err := os.ReadFile(songEntityReportPath()); err != nil || !bytes.Equal(old, report.Bytes()) {
		if err := writeFileAtomic(songEntityReportPath(), report.Bytes()); err != nil {
			slog.Error("song entities: write report", "err", err)
		}
	}
	slog.Info("song entities: rebuilt", "variants", r.variants, "songs", r.entities, "multi", r.multi,
		"merges", len(b.merged), "vetoed", len(b.vetoed), "took", time.Since(start).Round(time.Millisecond))
	if prev != nil {
		songEntityCompareLive(prev, table)
	}
	songEntityLive, songEntityLivePath = st, songEntityTablePath()
	return b
}

// songEntityCompareLive:全量建出来的 t 跟增量维护的那份 prev 比,两份里都有的写法不一样时记一行日志(歌手身份缓存、目录
// 名字、Spotify 演唱语言这些不在指纹里的输入变了也会不一样)。
func songEntityCompareLive(prev, t *songEntityTableFile) {
	inPrev, inNew := map[string]bool{}, map[string]bool{}
	for _, rec := range prev.Songs {
		for _, k := range rec.Variants {
			inPrev[k] = true
		}
	}
	for _, rec := range t.Songs {
		for _, k := range rec.Variants {
			inNew[k] = true
		}
	}
	var diff []string
	for _, k := range songEntityTableDiff(prev, t) {
		if inPrev[k] && inNew[k] {
			diff = append(diff, k)
		}
	}
	if len(diff) > 0 {
		slog.Info("song entities: full rebuild differs from the incrementally kept table", "variants", len(diff),
			"examples", diff[:min(len(diff), 3)])
	}
}

// updateSongEntityTable 增量重算一次(见 songentityincremental.go),返回重算的那一块(没有改动时为 nil)。实体表留在
// songEntityTableUnsaved,由常驻循环攒一会儿写(flushSongEntityTable)。第一次全量建表之前什么都不做。full 为 true 时要全量
// 建表。报告只在全量建表时写。
func updateSongEntityTable(now time.Time) (b *songEntityBuild, full bool) {
	songEntityRebuildMu.Lock()
	defer songEntityRebuildMu.Unlock()
	st := songEntityLive
	if st == nil || songEntityLivePath != songEntityTablePath() {
		return nil, false
	}
	start := time.Now()
	src, err := songEntityLiveSource(st.prepare)
	if err != nil {
		return nil, false
	}
	up, err := st.update(src, now)
	if err != nil {
		songEntityLive = nil
		return nil, true
	}
	if up == nil {
		return nil, false
	}
	if keys := writeBackSongEntityIDs(up.table, src.cache); len(keys) > 0 {
		saveSongEntityIDs(keys)
	}
	songEntityTableUnsaved = up.table
	slog.Info("song entities: updated", "changed", up.changed, "removed", up.removed, "block", len(up.build.variants),
		"songs", len(up.table.Songs), "took", time.Since(start).Round(time.Millisecond))
	return up.build, false
}

// flushSongEntityTable:增量重算攒着的实体表写盘。写失败留着,下一次到点再写(全量建表会先拿它当种子、再整份写)。
// 开关关着时丢掉不写,别把 removeSongEntityFiles 删掉的派生文件写回来。常驻循环到点调,引擎退出前 main 再调一次。
func flushSongEntityTable() {
	songEntityRebuildMu.Lock()
	defer songEntityRebuildMu.Unlock()
	t := songEntityTableUnsaved
	if t == nil {
		return
	}
	if !features().SongEntityShadow {
		songEntityTableUnsaved = nil
		return
	}
	if err := writeSongEntityTableIfChanged(t); err != nil {
		slog.Error("song entities: write table", "err", err)
		return
	}
	songEntityTableUnsaved = nil
}

// songEntityWritten:盘上那份实体表去掉 built_at 之后的摘要。增量重算、全量建表的结果常常跟盘上那份只差 built_at
// (每次都是这一刻),逐字一样时不再整份重写(约 5 MB,增量重算后一分钟一次、每次启动全量建表一次)。写成功、或全量建表
// 从盘上读种子时记下;路径不同(单测换了配置目录)不算。只在持有 songEntityRebuildMu 时读写。见 15 章决策 51。
var songEntityWritten struct {
	path   string
	digest [sha256.Size]byte
}

// writeSongEntityTableTo 写出 t,字节跟 json.Marshal(t) 一样。
func writeSongEntityTableTo(w io.Writer, t *songEntityTableFile) error {
	head := *t
	head.Songs = map[string]songEntityRecord{}
	return writeJSONWithMap(w, &head, "songs", t.Songs)
}

// songEntityTableDigest:去掉 built_at(按 0 算)之后的摘要。
func songEntityTableDigest(t *songEntityTableFile) (digest [sha256.Size]byte, err error) {
	c := *t
	c.BuiltAt = 0
	h := sha256.New()
	if err := writeSongEntityTableTo(h, &c); err != nil {
		return digest, err
	}
	return [sha256.Size]byte(h.Sum(nil)), nil
}

// writeSongEntityTableIfChanged 写实体表;去掉 built_at 之后跟盘上那份一样、文件也还在就不写。
func writeSongEntityTableIfChanged(t *songEntityTableFile) error {
	path := songEntityTablePath()
	digest, err := songEntityTableDigest(t)
	if err != nil {
		return err
	}
	if songEntityWritten.path == path && songEntityWritten.digest == digest {
		if _, err := os.Stat(path); err == nil {
			return nil
		}
	}
	if err := writeFileAtomicFrom(path, func(w io.Writer) error { return writeSongEntityTableTo(w, t) }); err != nil {
		return err
	}
	songEntityWritten.path, songEntityWritten.digest = path, digest
	return nil
}

// saveSongEntityIDs:写回了实体 id 之后落盘,在写实体表之前(18 章决策 8 的顺序)。写回的条目当场写进待落盘小文件(App 叠上去
// 就看得到,下次启动叠回内存),整份落盘跟别的改动一起攒(enrichpending.go):新歌一进缓存、补扫补到一个名字都会走到这里,
// 当场整份写的话预取一张专辑就是一首一次。小文件里是完整条目,攒到 enrichPendingMaxKeys 条(规则一改整批写回)就当场整份写。
// keys 里有正在播的那首就当场重写它的单条快照:App 查当前这首先看快照,快照比主缓存新时不看小文件,不重写的话这首的
// `song` 要等下一次写快照或整份落盘才看得到。见 15 章决策 38。
func saveSongEntityIDs(keys []string) {
	for _, k := range keys {
		notePlayingEntryChanged(k)
	}
	enrichMu.Lock()
	full := len(enrichPendingKeys) >= enrichPendingMaxKeys
	enrichMu.Unlock()
	if !full {
		enrichPendingNow()
		requestEnrichBackgroundSave()
		return
	}
	if err := saveEnrichCacheChecked(); err != nil {
		slog.Error("song entities: save song ids", "err", err)
	}
}

// removeSongEntityFiles:开关关着时删掉两个派生文件(用户判断文件不动)。
func removeSongEntityFiles() {
	for _, p := range []string{songEntityTablePath(), songEntityReportPath()} {
		err := os.Remove(p)
		noteFileErr("remove", p, err)
		if err == nil {
			slog.Info("song entities: switched off, removed derived file", "path", p)
		}
	}
}

// readSongEntityTable 读上一份实体表(给 id 延续当种子);缺失、坏掉、版本对不上都返回 nil。
func readSongEntityTable(path string) *songEntityTableFile {
	data, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return nil
	}
	var t songEntityTableFile
	if err := json.Unmarshal(data, &t); err != nil {
		noteFileErr("decode", path, err)
		return nil
	}
	if t.Version != songEntityTableVersion {
		return nil
	}
	return &t
}

// songEntitySeedRecord:一首歌里,延续实体 id、建立时刻、共享组编号要看的那几样。songEntityBuild.table 从 old 里多用一样,
// 这里和 readSongEntityTableSeed 都要跟着加,漏了那一样重建一次就没了。
type songEntitySeedRecord struct {
	Created  int64    `json:"created"`
	Variants []string `json:"variants"`
	Share    []int    `json:"share"`
}

var songEntityTableHead = lazyRE(`^\{"version":\d+,"built_at":(\d+),`)

// readSongEntityTableSeed 读上一份实体表当种子,一条一条解,只留 songEntitySeedRecord 那几样和重定向;同时按读到的字节记下盘上这份的摘要
// (songEntityWritten)。缺失、坏掉、版本对不上都返回 nil。
func readSongEntityTableSeed(path string) *songEntityTableFile {
	f, err := os.Open(path)
	if err != nil {
		noteFileErr("read", path, err)
		return nil
	}
	defer f.Close()
	r := bufio.NewReaderSize(f, 64<<10)
	h := sha256.New()
	// 摘要按 built_at 是 0 算:开头那段先写进去,读的人照样从头读。
	head, _ := r.Peek(64)
	m := songEntityTableHead.FindSubmatchIndex(head)
	if m != nil {
		h.Write(head[:m[2]])
		h.Write([]byte{'0'})
	} else {
		m = []int{0, 0, 0, 0}
	}
	lead := bytes.Clone(head[:m[3]])
	r.Discard(len(lead))
	body := io.TeeReader(r, h)
	t := &songEntityTableFile{Songs: map[string]songEntityRecord{}}
	dec := json.NewDecoder(io.MultiReader(bytes.NewReader(lead), body))
	err = decodeJSONObject(dec, func(key string) error {
		switch key {
		case "version":
			return dec.Decode(&t.Version)
		case "built_at":
			return dec.Decode(&t.BuiltAt)
		case "songs":
			return decodeJSONObject(dec, func(id string) error {
				var s songEntitySeedRecord
				if err := dec.Decode(&s); err != nil {
					return err
				}
				t.Songs[id] = songEntityRecord{Created: s.Created, Variants: s.Variants, Share: s.Share}
				return nil
			})
		case "redirects":
			return dec.Decode(&t.Redirects)
		}
		var skipped json.RawMessage
		return dec.Decode(&skipped)
	})
	if err == nil {
		if _, more := dec.Token(); more != io.EOF {
			err = errors.New("data after the table")
		}
	}
	if err != nil {
		noteFileErr("decode", path, err)
		return nil
	}
	if t.Version != songEntityTableVersion {
		return nil
	}
	if len(lead) > 0 {
		songEntityWritten.path, songEntityWritten.digest = path, [sha256.Size]byte(h.Sum(nil))
	}
	return t
}

// readSongEntityUserSplits 读用户拆开过的写法对(songPairKey);文件不存在或解不开时没有。只读命令用。
func readSongEntityUserSplits(path string) map[string]bool {
	splits, err := readSongEntityUserSplitsChecked(path)
	if err != nil {
		return nil
	}
	return splits
}

// readSongEntityUserSplitsChecked:同 readSongEntityUserSplits,只有文件不存在才算没有拆开;读出错、解不开返回错误。
// 常驻进程拿它建表:按「没有拆开」建,拆开过的写法会被合回去、歌词也跟着同步。
func readSongEntityUserSplitsChecked(path string) (map[string]bool, error) {
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var f songEntityUserFile
	if err := json.Unmarshal(data, &f); err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	out := map[string]bool{}
	for _, p := range f.UserSplits {
		if len(p) == 2 && p[0] != "" && p[1] != "" && p[0] != p[1] {
			out[songPairKey(p[0], p[1])] = true
		}
	}
	return out, nil
}

// writeBackSongEntityIDs 把实体表里每条写法的实体 id 写进条目的 `song`、共享组编号写进 `song_share`,返回改了的写法。
// 缓存里已经没有的写法跳过;snap 是建表读的那份缓存,条目上的 `song` / `song_share` 在那之后被改过(建表期间用户拆开了)的
// 也跳过,不拿旧快照建出来的 id 盖回去(拆开那边已经请了重建)。
func writeBackSongEntityIDs(t *songEntityTableFile, snap enrichMap) []string {
	enrichMu.Lock()
	defer enrichMu.Unlock()
	var changed []string
	for id, rec := range t.Songs {
		for i, k := range rec.Variants {
			share := 0
			if i < len(rec.Share) {
				share = rec.Share[i]
			}
			e, ok := enrichCache.briefAt(k)
			if !ok || (e.Song == id && e.SongShare == share) {
				continue
			}
			if was, _ := snap.briefAt(k); e.Song != was.Song || e.SongShare != was.SongShare {
				continue
			}
			e = enrichCache.at(k)
			e.Song, e.SongShare = id, share
			enrichCache.set(k, e)
			noteEnrichPendingLocked(k)
			changed = append(changed, k)
		}
	}
	if len(changed) > 0 {
		enrichDirty = true
	}
	return changed
}

// songEntitySeed:条目上记着的实体 id(`song`)和共享组编号(`song_share`),建表时给 id、组号延续当种子。
type songEntitySeed struct {
	song  string
	share int
}

// songShareNumbers:一个实体里各共享组的编号(groups 按组里第一条写法的先后排,每组是写法键)。跟上一次共有写法最多的组沿用
// 那个编号(同样多取小的编号、再取排在前面的组),一个编号只给一组;其余组按先后取最小的空号。prev 是写法 → 它上一次在这个实体里
// 的组号。编号按成员先后重排的话,一条键小的写法挂进第二组就会让两组对调编号、整组写回(18 章决策 60)。
func songShareNumbers(groups [][]string, prev map[string]int) []int {
	type claim struct{ group, number, shared int }
	var claims []claim
	for gi, keys := range groups {
		count := map[int]int{}
		for _, k := range keys {
			if n, ok := prev[k]; ok {
				count[n]++
			}
		}
		for n, c := range count {
			claims = append(claims, claim{group: gi, number: n, shared: c})
		}
	}
	sort.Slice(claims, func(i, j int) bool {
		x, y := claims[i], claims[j]
		if x.shared != y.shared {
			return x.shared > y.shared
		}
		if x.number != y.number {
			return x.number < y.number
		}
		return x.group < y.group
	})
	out := make([]int, len(groups))
	assigned := make([]bool, len(groups))
	used := map[int]bool{}
	for _, c := range claims {
		if assigned[c.group] || used[c.number] {
			continue
		}
		out[c.group], assigned[c.group], used[c.number] = c.number, true, true
	}
	next := 0
	for gi := range groups {
		if assigned[gi] {
			continue
		}
		for used[next] {
			next++
		}
		out[gi], used[next] = next, true
	}
	return out
}

// table 把这次建表的结果整理成实体表文件。id 延续的种子:songs(写法键 → 条目上的 `song` / `song_share`)优先,其次是 old
// (上一份实体表);都没有时新开。建立时刻只有旧表里有,只从 `song` 来的 id 按 now 算。共享组编号也延续(songShareNumbers)。
func (b *songEntityBuild) table(old *songEntityTableFile, songs map[string]songEntitySeed, now time.Time) *songEntityTableFile {
	seeds, created := map[string]string{}, map[string]int64{}
	if old != nil {
		for id, s := range old.Songs {
			created[id] = s.Created
			for _, k := range s.Variants {
				seeds[k] = id
			}
		}
	}
	for k, s := range songs {
		seeds[k] = s.song
	}
	// prevShare:写法 k 上一次在实体 id 里的共享组编号;上一次不在这个实体里时 ok 为 false。
	prevShare := func(k, id string) (int, bool) {
		if s, ok := songs[k]; ok && s.song != "" {
			return s.share, s.song == id
		}
		if old == nil {
			return 0, false
		}
		rec, ok := old.Songs[id]
		if !ok {
			return 0, false
		}
		for i, v := range rec.Variants {
			if v == k {
				if i < len(rec.Share) {
					return rec.Share[i], true
				}
				return 0, true
			}
		}
		return 0, false
	}
	keys := make([][]string, len(b.clusters))
	flat := make([]string, 0, len(b.variants)) // 各首歌的写法键放在同一块里,不各占一小块
	for ci, members := range b.clusters {
		from := len(flat)
		for _, m := range members {
			flat = append(flat, b.variants[m].key)
		}
		keys[ci] = flat[from:len(flat):len(flat)]
	}
	ids, redirects := songEntityIDs(keys, seeds, created, newSongEntityID)
	t := &songEntityTableFile{Version: songEntityTableVersion, BuiltAt: now.Unix(), Songs: map[string]songEntityRecord{}, Redirects: map[string]string{}}
	edgesOf := make([][]songEdgeRecord, len(b.clusters))
	for i, e := range b.edges {
		ca, cb := b.entityOf[e.a], b.entityOf[e.b]
		if b.edgeVeto[i] || ca != cb {
			continue
		}
		edgesOf[ca] = append(edgesOf[ca], songEdgeRecord{Kind: e.kind, A: b.variants[e.a].key, B: b.variants[e.b].key, Value: e.value, CountOnly: e.countOnly})
	}
	var more []byte // 各首歌的 more 接成一整块,建完再切开
	moreEnd := make([]int, len(b.clusters))
	for ci, members := range b.clusters {
		rec := songEntityRecord{Created: now.Unix(), Variants: keys[ci]}
		detail := songEntityMore{Evidence: edgesOf[ci]}
		if c, ok := created[ids[ci]]; ok {
			rec.Created = c
		}
		var order []int // 共享组的根,按组里第一条写法的先后
		groupKeys := map[int][]string{}
		for _, m := range members {
			r := b.shareOf[m]
			if _, ok := groupKeys[r]; !ok {
				order = append(order, r)
			}
			groupKeys[r] = append(groupKeys[r], b.variants[m].key)
		}
		groupList := make([][]string, len(order))
		for i, r := range order {
			groupList[i] = groupKeys[r]
		}
		prev := map[string]int{}
		for _, k := range keys[ci] {
			if n, ok := prevShare(k, ids[ci]); ok {
				prev[k] = n
			}
		}
		numbers := songShareNumbers(groupList, prev)
		groups := make(map[int]int, len(order))
		for i, r := range order {
			groups[r] = numbers[i]
		}
		lo, hi := 0.0, 0.0
		seen := map[string]bool{}
		for _, m := range members {
			rec.Share = append(rec.Share, groups[b.shareOf[m]])
			v := &b.variants[m]
			if d := v.durationSecs; d > 0 {
				if lo == 0 || d < lo {
					lo = d
				}
				hi = max(hi, d)
			}
			for _, g := range v.ids {
				if seen[g.ns+"\x1f"+g.id+"\x1f"+g.level.String()] {
					continue
				}
				seen[g.ns+"\x1f"+g.id+"\x1f"+g.level.String()] = true
				detail.IDs.add(g.ns, songIDRecord{ID: g.id, Level: g.level.String()})
			}
		}
		if len(groups) <= 1 {
			rec.Share = nil
		}
		if hi > 0 {
			detail.DurationSecs = []float64{lo, hi}
		}
		detail.IDs = detail.IDs.sorted()
		if one, err := detail.encode(); err != nil {
			slog.Error("song entities: encode record", "song", ids[ci], "err", err)
		} else {
			more = append(more, one...)
		}
		moreEnd[ci] = len(more)
		t.Songs[ids[ci]] = rec
	}
	from, all := 0, string(more)
	for ci, end := range moreEnd {
		rec := t.Songs[ids[ci]]
		rec.more, from = all[from:end], end
		t.Songs[ids[ci]] = rec
	}
	for _, v := range b.vetoed {
		t.Vetoed = append(t.Vetoed, songVetoRecord{Reason: v.reason, Kind: v.edge.kind,
			A: b.variants[v.edge.a].key, B: b.variants[v.edge.b].key, X: b.variants[v.x].key, Y: b.variants[v.y].key})
	}
	// 重定向压平:旧表里指向的 id 这次又被并走的,直接指到现在的 id;指向已经不存在的 id 的丢掉。
	for from, to := range redirects {
		t.Redirects[from] = to
	}
	// 旧表里的 id 这次没分到实体、也没记重定向(种子全被条目上的 `song` 盖掉了):指向拿走它写法最多的那个实体。
	if old != nil {
		of := map[string]string{}
		for id, rec := range t.Songs {
			for _, k := range rec.Variants {
				of[k] = id
			}
		}
		for id, s := range old.Songs {
			if _, live := t.Songs[id]; live {
				continue
			}
			if _, ok := t.Redirects[id]; ok {
				continue
			}
			count, best := map[string]int{}, ""
			for _, k := range s.Variants {
				to := of[k]
				if to == "" {
					continue
				}
				count[to]++
				if best == "" || count[to] > count[best] || (count[to] == count[best] && to < best) {
					best = to
				}
			}
			if best != "" {
				t.Redirects[id] = best
			}
		}
	}
	if old != nil {
		for from, to := range old.Redirects {
			if next, ok := t.Redirects[to]; ok {
				to = next
			}
			if _, live := t.Songs[to]; live {
				if _, stillLive := t.Songs[from]; !stillLive {
					t.Redirects[from] = to
				}
			}
		}
	}
	if len(t.Redirects) == 0 {
		t.Redirects = nil
	}
	return t
}
