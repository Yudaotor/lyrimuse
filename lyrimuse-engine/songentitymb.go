package main

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	neturl "net/url"
	"os"
	"sort"
	"sync"
	"time"
)

// MusicBrainz 按 ISRC 补录音(歌曲实体阶段 2,18 章决策 14):缓存里能当证据的号逐个问 MusicBrainz,唯一命中的录音 id 按号
// 存进 `lyrimuse-mb-recordings.json`(派生数据,丢了重取)。建实体表时同一个录音 id 的写法连强证据边:再版换号、两家发行商
// 各登记一套的同一份录音靠它连上。

const (
	mbRecordingsFileVersion = 1
	mbRecordingsDelay       = 8 * time.Minute
	mbRecordingsInterval    = 24 * time.Hour
	// mbRecordingsRetry:这一轮没问完(断网)时,隔这么久再接着问,不等到第二天。
	mbRecordingsRetry   = time.Hour
	mbRecordingsRecheck = 365 * 24 * time.Hour
	// mbRecordingsSaveEvery:每问成这么多个号落一次盘,被重启时最多丢这么多。退出那一刻的落盘常赶不上进程结束,不能指望它;
	// 见 18 章决策 14。
	mbRecordingsSaveEvery = 20
	// 请求失败(超时、断线、5xx)时退避这么久再问,连续失败 mbRecordingsMaxFailures 次才停。被限流(503)的不算失败,
	// 放回队尾,间隔由 mbpace.go 拉长。
	mbRecordingsBackoff     = 30 * time.Second
	mbRecordingsMaxFailures = 5
	// mbRecordingsCodeTries:同一个号问不成(超时、断线、5xx,不含被限流挡下)这么多次就挪到队尾,先问后面的。
	// 小于 mbRecordingsMaxFailures:有的号每次都超时,一直重问它会把整轮耗完。见 18 章决策 89。
	mbRecordingsCodeTries = 2
	// mbRecordingsProgressEvery:一轮里隔多久记一行进度。
	mbRecordingsProgressEvery = time.Hour
	songIDMBRecording         = "mb_recording"
)

// mbISRCRecord:一个号在 MusicBrainz 上对应的录音。Recordings 是命中几条(0 = 没有这个号);只有唯一命中时才有 Recording。
type mbISRCRecord struct {
	Recording  string `json:"recording,omitempty"`
	Recordings int    `json:"recordings"`
	Checked    int64  `json:"checked"`
	// Artists:唯一命中那条录音署名里各位歌手的 MBID,按署名顺序;问的时候没带署名(旧条目)时为空。
	Artists []string `json:"artists,omitempty"`
}

type mbRecordingsFile struct {
	Version int                     `json:"version"`
	ISRCs   map[string]mbISRCRecord `json:"isrcs"`
}

func mbRecordingsPath() string { return cacheFilePath(clientName + "-mb-recordings.json") }

// readMBRecordings 读补扫结果;缺失、坏掉、版本对不上都返回空表。
func readMBRecordings(path string) map[string]mbISRCRecord {
	out := map[string]mbISRCRecord{}
	data, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return out
	}
	var f mbRecordingsFile
	if err := json.Unmarshal(data, &f); err != nil {
		noteFileErr("decode", path, err)
		return out
	}
	if f.Version != mbRecordingsFileVersion || f.ISRCs == nil {
		return out
	}
	return f.ISRCs
}

// mbRecordingsWriteMu:补扫和提交时现查(lbisrc.go)都写这份文件,写之前在锁里把盘上有、自己手上没有的号并进来,
// 谁也不冲掉谁刚写的。
var mbRecordingsWriteMu sync.Mutex

// saveMBRecordingsMerged 把 have 写回盘:盘上有而 have 里没有的号先并进 have。
func saveMBRecordingsMerged(path string, have map[string]mbISRCRecord) error {
	mbRecordingsWriteMu.Lock()
	defer mbRecordingsWriteMu.Unlock()
	for code, rec := range readMBRecordings(path) {
		if _, ok := have[code]; !ok {
			have[code] = rec
		}
	}
	return writeMBRecordings(path, have)
}

func writeMBRecordings(path string, isrcs map[string]mbISRCRecord) error {
	data, err := json.Marshal(mbRecordingsFile{Version: mbRecordingsFileVersion, ISRCs: isrcs})
	if err != nil {
		return err
	}
	return writeFileAtomic(path, data)
}

// mbRecordingsDue:缓存里能当证据的号(写法上级别 verified 以上的)里没问过、或问过超过 mbRecordingsRecheck 的,排好序。
func mbRecordingsDue(entries map[string]enrichEntry, have map[string]mbISRCRecord, now time.Time) []string {
	seen := map[string]bool{}
	var out []string
	for k, e := range entries {
		if len(e.ISRCs) == 0 {
			continue
		}
		for _, g := range songVariantOf(k, e, false).ids {
			if g.ns != songIDISRC || g.level < songIDVerified || seen[g.id] {
				continue
			}
			seen[g.id] = true
			if rec, ok := have[g.id]; ok && now.Sub(time.Unix(rec.Checked, 0)) < mbRecordingsRecheck {
				continue
			}
			out = append(out, g.id)
		}
	}
	sort.Strings(out)
	return out
}

// lookupMBRecording 问一个号,排 musicbrainzThrottle。MusicBrainz 明确说没有(404,或者这个号它不收的 400,mbDefinitiveMiss)
// 也算问成:重问也不会变,当失败的话连续几次就停、下一轮又从这个号问起,后面的号永远轮不到。被限速、网络不通、ctx 取消
// 时 ok 为 false。
func lookupMBRecording(ctx context.Context, code string) (mbISRCRecord, bool) {
	rec, err := askMBRecording(ctx, code)
	return rec, err == nil
}

// askMBRecording 同 lookupMBRecording,没问成时交出原因。
func askMBRecording(ctx context.Context, code string) (mbISRCRecord, error) {
	if err := musicbrainzThrottle(ctx); err != nil {
		return mbISRCRecord{}, err
	}
	var resp struct {
		Recordings []struct {
			ID           string `json:"id"`
			ArtistCredit []struct {
				Artist struct {
					ID string `json:"id"`
				} `json:"artist"`
			} `json:"artist-credit"`
		} `json:"recordings"`
	}
	url := "https://musicbrainz.org/ws/2/isrc/" + neturl.PathEscape(code) + "?inc=artist-credits&fmt=json"
	body, err := mbFetchBody(ctx, url)
	if err == nil {
		err = json.Unmarshal(body, &resp)
	}
	if mbDefinitiveMiss(err) {
		return mbISRCRecord{}, nil
	}
	if err != nil {
		return mbISRCRecord{}, err
	}
	rec := mbISRCRecord{Recordings: len(resp.Recordings)}
	if len(resp.Recordings) == 1 {
		rec.Recording = resp.Recordings[0].ID
		for _, c := range resp.Recordings[0].ArtistCredit {
			if c.Artist.ID != "" {
				rec.Artists = append(rec.Artists, c.Artist.ID)
			}
		}
	}
	return rec, nil
}

// fetchMBRecordings 逐个问,结果并进 have,返回问成了几个。两次之间隔多久由 lookup 里的 mbIdle 管。被限流挡下的(mbHeldBack)
// 放回队尾、接着问后面的,不管连着几次都不停这一轮。别的失败等 backoff 再问,同一个号满 mbRecordingsCodeTries 次就挪到队尾并记进
// slow,已经在 slow 里的这一轮不再问;slow 里的号一开始就排在最后。连续 mbRecordingsMaxFailures 次失败(断网)就停,下次再来,
// 中间收到过限流应答说明连得上,重新数。每问成 mbRecordingsSaveEvery 个调一次 save。
func fetchMBRecordings(ctx context.Context, codes []string, have map[string]mbISRCRecord, now time.Time, backoff time.Duration,
	lookup func(ctx context.Context, code string) (mbISRCRecord, error), slow map[string]bool, save func()) int {
	queue := slowMBCodesLast(codes, slow)
	settled, failures, tries := 0, 0, 0
	for len(queue) > 0 {
		if !waitLowPowerOff(ctx) {
			break
		}
		code := queue[0]
		rec, err := lookup(ctx, code)
		if err == nil {
			failures, tries = 0, 0
			queue = queue[1:]
			delete(slow, code)
			rec.Checked = now.Unix()
			have[code] = rec
			settled++
			if settled%mbRecordingsSaveEvery == 0 {
				save()
			}
			continue
		}
		if ctx.Err() != nil {
			break
		}
		if mbHeldBack(err) {
			if !errors.Is(err, errHostGuarded) {
				failures = 0
			}
			tries = 0
			queue = append(queue[1:], code)
			continue
		}
		if tries++; tries >= mbRecordingsCodeTries {
			tries = 0
			queue = queue[1:]
			if !slow[code] {
				queue = append(queue, code)
			}
			slow[code] = true
		}
		if failures++; failures >= mbRecordingsMaxFailures || !sleepCtx(ctx, backoff) {
			break
		}
	}
	return settled
}

// slowMBCodesLast 把 slow 里的号挪到最后,其余次序不变。返回新切片。
func slowMBCodesLast(codes []string, slow map[string]bool) []string {
	out := make([]string, 0, len(codes)+len(slow))
	var last []string
	for _, c := range codes {
		if slow[c] {
			last = append(last, c)
		} else {
			out = append(out, c)
		}
	}
	return append(out, last...)
}

// mbRecordingsSlow:这个进程里问着总不成的号,每一轮排在最后。只有补扫那一个 goroutine 读写。
var mbRecordingsSlow = map[string]bool{}

// startMBRecordingsSweep 由 poller 单开一个 goroutine:启动后 mbRecordingsDelay 补一次,之后每 mbRecordingsInterval 一次,
// 没问完就隔 mbRecordingsRetry 接着问;补到了新结果、实体表开着,就重建一次实体表。
func startMBRecordingsSweep(ctx context.Context) {
	timer := newWallTimer(mbRecordingsDelay)
	defer timer.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-timer.C:
		}
		if !timer.Due(time.Now()) {
			continue
		}
		if !waitLowPowerOff(ctx) {
			return
		}
		next := mbRecordingsInterval
		if features().SongEntityPhase2 {
			settled, done := sweepMBRecordings(ctx, mbRecordingsPath(), time.Now())
			if settled > 0 && features().SongEntityShadow {
				requestSongEntityEvidenceRebuild()
			}
			if !done {
				next = mbRecordingsRetry
			}
		}
		timer.Reset(next)
	}
}

// sweepMBRecordings 补一轮,返回这一轮问成了几个号、到期的是不是都问完了。
func sweepMBRecordings(ctx context.Context, path string, now time.Time) (int, bool) {
	enrichMu.Lock()
	entries := make(map[string]enrichEntry, len(enrichCache))
	for k, v := range enrichCache {
		entries[k] = v
	}
	enrichMu.Unlock()
	have := readMBRecordings(path)
	due := mbRecordingsDue(entries, have, now)
	if len(due) == 0 {
		return 0, true
	}
	reported := time.Now()
	save := func() {
		if err := saveMBRecordingsMerged(path, have); err != nil {
			slog.Error("song entities: write mb recordings", "err", err)
		}
		// 一轮能跑几天,跑到一半也要看得出进度。
		if time.Since(reported) >= mbRecordingsProgressEvery {
			reported = time.Now()
			slog.Info("song entities: mb recordings progress", "due", len(due), "known", len(have))
		}
	}
	ctx = withMBPatient(ctx)
	settled := fetchMBRecordings(withBackgroundOutbound(ctx), due, have, now, mbRecordingsBackoff, askMBRecording, mbRecordingsSlow, save)
	save()
	slog.Info("song entities: mb recordings swept", "due", len(due), "settled", settled, "known", len(have))
	return settled, settled == len(due)
}

var (
	mbRecordingsMemoMu    sync.Mutex
	mbRecordingsMemo      map[string]mbISRCRecord
	mbRecordingsMemoMTime time.Time
	mbRecordingsMemoSize  int64
	mbRecordingsMemoPath  string
)

// mbRecordingForISRC:MusicBrainz 补扫对这个号唯一命中的录音 id,没有返回空串。补扫文件改了才重读。ListenBrainz 上报用(lb.go)。
func mbRecordingForISRC(code string) string {
	rec, _ := mbRecordingRecord(code)
	return rec.Recording
}

// mbRecordingRecord:补扫文件里这个号的结论;known=false 是还没问过。补扫文件改了才重读。
func mbRecordingRecord(code string) (rec mbISRCRecord, known bool) {
	if code == "" {
		return mbISRCRecord{}, false
	}
	path := mbRecordingsPath()
	info, err := os.Stat(path)
	if err != nil {
		return mbISRCRecord{}, false
	}
	mbRecordingsMemoMu.Lock()
	defer mbRecordingsMemoMu.Unlock()
	if mbRecordingsMemo == nil || path != mbRecordingsMemoPath || !info.ModTime().Equal(mbRecordingsMemoMTime) || info.Size() != mbRecordingsMemoSize {
		mbRecordingsMemo, mbRecordingsMemoPath = readMBRecordings(path), path
		mbRecordingsMemoMTime, mbRecordingsMemoSize = info.ModTime(), info.Size()
	}
	rec, known = mbRecordingsMemo[code]
	return rec, known
}

// storeMBRecording 把一个号现查的结论并进补扫文件。
func storeMBRecording(code string, rec mbISRCRecord) error {
	mbRecordingsWriteMu.Lock()
	defer mbRecordingsWriteMu.Unlock()
	path := mbRecordingsPath()
	have := readMBRecordings(path)
	have[code] = rec
	return writeMBRecordings(path, have)
}

// attachMBRecordings:写法上级别够格的号唯一命中的录音 id,记成一种强 id(级别跟号一样),同一个录音 id 的写法连证据边。
func attachMBRecordings(vs []songVariant, recs map[string]mbISRCRecord) {
	for i := range vs {
		v := &vs[i]
		var add []songGradedID
		for _, g := range v.ids {
			if g.ns != songIDISRC || g.level < songIDVerified {
				continue
			}
			rec, ok := recs[g.id]
			if !ok || rec.Recording == "" {
				continue
			}
			dup := false
			for j := range add {
				if add[j].id == rec.Recording {
					add[j].level = max(add[j].level, g.level)
					dup = true
				}
			}
			if !dup {
				add = append(add, songGradedID{ns: songIDMBRecording, id: rec.Recording, level: g.level})
			}
		}
		v.ids = append(v.ids, add...)
	}
}
