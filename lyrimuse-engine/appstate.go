package main

import (
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"reflect"
	"sync"
	"syscall"
	"time"
)

// App → 引擎的播放状态文件:App(Swift 侧 PlaybackStateFile.swift)整份写出「此刻在放什么、放到哪」,
// 这里只读、从不删改。
//
// 契约(字段含义、序号语义、新鲜度)与 Swift 侧一致,样例在 shared/testdata/playback-state/,两侧测试各跑一遍;
// 改字段两边一起改。
//
//   - 位置是播放器的真实播放时间(已含各播放器的修正),不含任何歌词偏移;读方按 secs + (now − at_ms) × rate 外推。
//   - play_seq:每开始播一首加一,同一首重新起播也加一;从停播回到同一首不加。只在同一个 app_pid 内比较。
//   - anchor_seq:位置每出现一次不连续(拖动、恢复、校准跳变)加一。
//   - holding:App 读不到播放器、还在宽限期里按住上一份状态,内容是旧的;引擎不按它计收听时长。
//   - low_power:系统开着低电量模式,引擎据此停下后台批量活(lowpower.go)。
//   - App 放歌时每 5 秒、别的状态每 30 秒重写一次;超过 appStateFreshnessFor 没更新(写出时刻落在此刻之后同样多也算)、进程不在、
//     写着 exiting、契约版本不认识,都算不可用。
//
// 两份 App 短暂并存(新实例请走旧实例的那几秒)时两边都会写,认启动时刻更晚、进程还在的那一份。
type appStateTags struct {
	Title  string `json:"title"`
	Artist string `json:"artist"`
	Album  string `json:"album"`
}

type appStateRadio struct {
	StationHash string `json:"station_hash"`
	StationName string `json:"station_name,omitempty"`
	TalkBreak   bool   `json:"talk_break"`
	StationCard bool   `json:"station_card"`
}

type appStateTrack struct {
	PlaySeq        int64          `json:"play_seq"`
	Title          string         `json:"title"`
	Artist         string         `json:"artist"`
	Album          string         `json:"album"`
	Raw            appStateTags   `json:"raw"`
	AppliedFixRev  int64          `json:"applied_fix_rev"`
	DurationSecs   *float64       `json:"duration_secs,omitempty"`
	CatalogTrackID *int64         `json:"catalog_track_id,omitempty"`
	TrackNumber    *int           `json:"track_number,omitempty"`
	MediaType      string         `json:"media_type,omitempty"`
	MusicVideo     bool           `json:"music_video"`
	Radio          *appStateRadio `json:"radio,omitempty"`
	Ad             bool           `json:"ad"`
	// SpotifyTrackID:在 Spotify 上放(原生客户端或网页版)时 `spotify:track:` 之后那段,App 核对过是这一首;没有为空。
	SpotifyTrackID string `json:"spotify_track_id,omitempty"`
	// AmazonTrackID:Amazon Music 这首在它日志里的曲目标识(`asin://<ASIN>`,播客是 `podcast://…`)。App 这一拍的位置
	// 是从日志认出这首时才有;没有为空。
	AmazonTrackID string `json:"amazon_track_id,omitempty"`
	// YouTubeMusicVideoID:Kaset 放这首时它报的 YouTube Music videoId;别的播放器为空。
	YouTubeMusicVideoID string `json:"youtube_music_video_id,omitempty"`
	// LocalFile:放本地文件的播放器(reAMP)正在放的文件路径,App 按它的进程号找到的;别的播放器、没找到时为空。
	LocalFile string `json:"local_file,omitempty"`
	// Spoken:QQ 音乐、酷狗这一条是不是有声书 / 有声节目(QQ 是 App 按歌曲详情判的,酷狗是 App 转述引擎记在条目里的
	// PlayerSpoken);App 还没判出来、或者不是这两家时没有这个键。
	Spoken *bool `json:"spoken,omitempty"`
	// SpokenPending:Spotify 网页版这一条是歌还是播客单集,App 还没认出来(平时一两秒内有结论)。有结论、不用等时没有这个键。
	SpokenPending bool `json:"spoken_pending,omitempty"`
	// AppleCatalogStream:Apple Music 从资料库放的这首是它目录里的音频(订阅 / 购买),App 问过 Music.app;CatalogTrackID 这时是
	// 资料库 persistent ID,不是目录 ID。别的情形没有这个键。
	AppleCatalogStream bool `json:"apple_catalog_stream,omitempty"`
	// Stream:Cog、foobar2000、reAMP 在放网络流(播放器报的时长不是正数)。App 给流补上缓存里的曲长之后 DurationSecs
	// 是正数,这个键照样在;别的情形没有这个键(02 章决策 281)。
	Stream bool `json:"stream,omitempty"`
}

type appStatePosition struct {
	Secs      float64 `json:"secs"`
	AtMs      int64   `json:"at_ms"`
	Rate      float64 `json:"rate"`
	AnchorSeq int64   `json:"anchor_seq"`
}

// at:在 t 时刻的位置(按写出时的速率外推,不早于写出时刻)。
func (p *appStatePosition) at(t time.Time) float64 {
	return p.Secs + max(t.Sub(time.UnixMilli(p.AtMs)).Seconds(), 0)*p.Rate
}

type appStateArtwork struct {
	SHA256  string `json:"sha256"`
	Mime    string `json:"mime"`
	Bytes   int    `json:"bytes"`
	PlaySeq int64  `json:"play_seq"`
	// Kind:空 = 封面;appArtworkKindVideoFrame = 视频帧(App 判成不像封面的那一类,不当封面用,见 03 章决策 39)。
	Kind string `json:"kind,omitempty"`
}

// appArtworkKindVideoFrame:App 交来的是视频帧。跟 Swift `PlaybackStateFile.Artwork.videoFrameKind` 是同一个字符串。
const appArtworkKindVideoFrame = "video_frame"

type appStateRecord struct {
	Schema         int               `json:"schema"`
	AppPID         int               `json:"app_pid"`
	AppStartedAtMs int64             `json:"app_started_at_ms"`
	Seq            int64             `json:"seq"`
	WrittenAtMs    int64             `json:"written_at_ms"`
	State          string            `json:"state"`
	Player         string            `json:"player"`
	Track          *appStateTrack    `json:"track,omitempty"`
	Position       *appStatePosition `json:"position,omitempty"`
	Artwork        *appStateArtwork  `json:"artwork,omitempty"`
	Holding        bool              `json:"holding,omitempty"`
	// LowPower:系统开着低电量模式,只在开着时有这个键(见 lowpower.go)。
	LowPower bool `json:"low_power,omitempty"`
}

// hasTrack:App 此刻认下了一首在放 / 暂停着的歌。
func (r appStateRecord) hasTrack() bool {
	return r.Track != nil && (r.State == "playing" || r.State == "paused")
}

const appStateSchema = 1

// appStateFreshnessFor:这份记录多久没更新算过期。App 放歌时 5 秒、暂停和停播时 30 秒保活一次(Swift
// PlaybackStateFile.heartbeatInterval(for:),两边一起改);阈值留三倍,不放歌时 App 没持有活动、计时器可能被 App Nap
// 推迟。App 崩了靠进程检查当场认出,这里只管它卡住不写。见 02 章决策 143。
func appStateFreshnessFor(state string) time.Duration {
	if state == "playing" {
		return 15 * time.Second
	}
	return 90 * time.Second
}

type appStateAvailability string

const (
	appStateAvailable   appStateAvailability = "available"
	appStateMissing     appStateAvailability = "missing"
	appStateUnreadable  appStateAvailability = "unreadable"
	appStateUnsupported appStateAvailability = "unsupported_schema"
	appStateStale       appStateAvailability = "stale"
	appStateExiting     appStateAvailability = "exiting"
	appStateProcessGone appStateAvailability = "process_gone"
)

// appStateUsable 判一份已解出的记录此刻能不能用。纯函数,测试覆盖;alive 由调用方注入。
// 写出时刻比此刻晚出 appStateFreshness 以上(系统时钟往回拨过)同样算过期:App 活着的话下一次保活就按新时钟写,
// App 卡住了也不会一直被当成新鲜的。
func appStateUsable(rec appStateRecord, now time.Time, alive func(pid int) bool) appStateAvailability {
	age := now.Sub(time.UnixMilli(rec.WrittenAtMs))
	fresh := appStateFreshnessFor(rec.State)
	switch {
	case rec.Schema != appStateSchema:
		return appStateUnsupported
	case rec.State == "exiting":
		return appStateExiting
	case rec.AppPID <= 0 || !alive(rec.AppPID):
		return appStateProcessGone
	case age > fresh || age < -fresh:
		return appStateStale
	}
	return appStateAvailable
}

func processAlive(pid int) bool {
	err := syscall.Kill(pid, 0)
	return err == nil || errors.Is(err, syscall.EPERM)
}

// appStateReader 按修改时间读播放状态文件,变了才解码。并发安全。
type appStateReader struct {
	path  string
	alive func(pid int) bool

	mu      sync.Mutex
	modTime time.Time
	size    int64
	rec     appStateRecord
	decoded bool
	broken  bool
	// version:采纳的记录每变一次加一。只推进 seq 与 written_at_ms 的保活重写不算变(sameAppStateContent),
	// 快速通道据此不为保活多跑一轮(02 章决策 89)。
	version uint64
}

func newAppStateReader(path string) *appStateReader {
	return &appStateReader{path: path, alive: processAlive}
}

// read 返回此刻的记录与它能不能用。文件没变就不重读;两份 App 并存时认启动更晚、进程还在的那一份。
func (r *appStateReader) read(now time.Time) (appStateRecord, appStateAvailability) {
	rec, avail, _ := r.readVersioned(now)
	return rec, avail
}

// readVersioned 同 read,另给出采纳内容的版本(见 appStateReader.version)。
func (r *appStateReader) readVersioned(now time.Time) (appStateRecord, appStateAvailability, uint64) {
	r.mu.Lock()
	defer r.mu.Unlock()
	info, err := os.Stat(r.path)
	if err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return appStateRecord{}, appStateMissing, r.version
		}
		return appStateRecord{}, appStateUnreadable, r.version
	}
	if !r.decoded || !info.ModTime().Equal(r.modTime) || info.Size() != r.size {
		r.modTime, r.size = info.ModTime(), info.Size()
		raw, readErr := os.ReadFile(r.path)
		var next appStateRecord
		if readErr != nil || json.Unmarshal(raw, &next) != nil {
			r.broken = true
		} else {
			r.broken = false
			if !r.decoded || !appStateSuperseded(r.rec, next, r.alive) {
				if !r.decoded || !sameAppStateContent(r.rec, next) {
					r.version++
				}
				r.rec, r.decoded = next, true
			}
		}
	}
	if r.broken {
		return appStateRecord{}, appStateUnreadable, r.version
	}
	return r.rec, appStateUsable(r.rec, now, r.alive), r.version
}

// appStateSuperseded:next 是另一个更早启动、而更晚启动的那份还活着的 App 写的 —— 不采纳。纯函数,测试覆盖。
func appStateSuperseded(held, next appStateRecord, alive func(pid int) bool) bool {
	return next.AppPID != held.AppPID && next.AppStartedAtMs < held.AppStartedAtMs && held.AppPID > 0 && alive(held.AppPID)
}

// sameAppStateContent:两份记录除了 seq 与 written_at_ms 都一样 —— App 的保活重写就是这样。纯函数,测试覆盖。
func sameAppStateContent(a, b appStateRecord) bool {
	a.Seq, a.WrittenAtMs = 0, 0
	b.Seq, b.WrittenAtMs = 0, 0
	return reflect.DeepEqual(a, b)
}

// appStateSnapshot 把一份记录换成引擎的快照结构,位置外推到 now。没有曲目时是零值(= 没在放)。
func appStateSnapshot(rec appStateRecord, now time.Time) snapshot {
	if !rec.hasTrack() {
		return snapshot{}
	}
	t := rec.Track
	s := snapshot{
		Title: t.Title, Artist: t.Artist, Album: t.Album, Bundle: rec.Player,
		Playing: rec.State == "playing", Radio: t.Radio != nil, NotAudio: t.MusicVideo,
		Spoken: t.Spoken != nil && *t.Spoken, SpokenPending: t.SpokenPending || (rec.Player == qqMusicBundleID && t.Spoken == nil),
		SpotifyTrackID: t.SpotifyTrackID, Stream: t.Stream,
	}
	if t.DurationSecs != nil {
		s.Duration, s.ReportedDuration = *t.DurationSecs, *t.DurationSecs
	}
	if p := rec.Position; p != nil {
		pos := p.at(now)
		if s.Duration > 0 && pos > s.Duration {
			pos = s.Duration
		}
		s.Position, s.AnchorTS, s.Rate = pos, now, p.Rate
	}
	return s
}
