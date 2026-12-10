package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// ytm-rs 的播放队列:没有脚本字典,对外遥控接口(Stream Deck 用的 WebSocket)默认关、也不给队列,读它设置文件 `app.ron`
// 里的会话快照(`session` 键:队列、当前序号、真在放的那一版)。快照由它的界面框架在窗口重绘时按 30 秒存、退出时再存,
// 窗口在后台时可能几小时不存:当前这首在快照里对不上就不认、退回同专辑预取。队列就是播放顺序(随机时另存一份
// 原顺序用来还原),循环档在同一个文件的 `repeat` 键。开着「放 MV 的歌曲版」(`play_songs`)、没开「显示视频」(`show_video`)
// 时 MV 那一格(`music_video`)放的是配对的歌曲版、歌名事先不知道,跳过不预取;上传的视频(`video`)照自己的名字放。
// 快照只存当前这首前 50、后 150 首(ytm-rs `SAVED_BEFORE` / `SAVED_AFTER`)。videoId 不交出去:交了解析时会按它问
// YouTube Music(是不是播客单集、原名署名),这是新的对外请求。见 02 章决策 352。

// ytmRsDataDirOverride:测试用,非空时代替 `~/Library/Application Support/ytm-rs`。
var ytmRsDataDirOverride string

func ytmRsDataDir() string {
	if ytmRsDataDirOverride != "" {
		return ytmRsDataDirOverride
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return filepath.Join(home, "Library/Application Support/ytm-rs")
}

type ytmRsSession struct {
	Queue     []ytmRsTrack `json:"queue"`
	Index     *int         `json:"index"`
	PlayingAs *ytmRsTrack  `json:"playing_as"`
}

type ytmRsTrack struct {
	Title   string `json:"title"`
	Artists []struct {
		Name string `json:"name"`
	} `json:"artists"`
	Album *struct {
		Name string `json:"name"`
	} `json:"album"`
	Duration   *float64 `json:"duration"`
	MusicVideo bool     `json:"music_video"`
	Video      bool     `json:"video"`
}

// artist:多位歌手按它报给系统会话的写法用「, 」连(ytm-rs 源码 Track::artist_line)。
func (t ytmRsTrack) artist() string {
	names := make([]string, 0, len(t.Artists))
	for _, a := range t.Artists {
		if n := strings.TrimSpace(a.Name); n != "" {
			names = append(names, n)
		}
	}
	return strings.Join(names, ", ")
}

func (t ytmRsTrack) albumName() string {
	if t.Album == nil {
		return ""
	}
	return t.Album.Name
}

// ytmRsSameSong:快照里这一条是不是播放器报的这一首(歌名、歌手按缓存键那一套归一后相同)。
func ytmRsSameSong(t ytmRsTrack, artist, title string) bool {
	if strings.TrimSpace(t.Title) == "" {
		return false
	}
	return loosenEnrichKey(legacyEnrichKey(t.artist(), t.Title, "")) == loosenEnrichKey(legacyEnrichKey(artist, title, ""))
}

// ytmRsSettings:app.ron 里要用的几项。
type ytmRsSettings struct {
	session   ytmRsSession
	repeat    string
	playSongs bool
	showVideo bool
}

// ytmRsSavedBefore / ytmRsSavedAfter:快照最多存当前这首之前、之后几首,跟 ytm-rs `src/ui/queue.rs` 的
// SAVED_BEFORE / SAVED_AFTER 同步改。
const (
	ytmRsSavedBefore = 50
	ytmRsSavedAfter  = 150
)

// ytmRsUpcomingFrom:按快照排出当前这首之后会放的几首。当前这首先看快照记的序号(那一格,或它真在放的歌曲版),
// 对不上再在队列里找唯一一条同名同歌手的;都对不上 ok=false。单曲循环没有要预取的;放到最后,列表循环接回开头、
// 不循环就到此为止(它的「自动播放」会再续一批,续什么事先不知道)。快照被截过(记的序号不小于 50,开头不是真开头;
// 或当前之后存满 150 首,末尾不是真末尾)时列表循环也停在末尾。后面全是跳过的 MV 时同样退回。纯函数,单测覆盖。
func ytmRsUpcomingFrom(s ytmRsSettings, artist, title string, n int) ([]upcomingTrack, bool) {
	q := s.session.Queue
	size := len(q)
	if size == 0 {
		return nil, false
	}
	pos := -1
	if i := s.session.Index; i != nil && *i >= 0 && *i < size {
		if ytmRsSameSong(q[*i], artist, title) || (s.session.PlayingAs != nil && ytmRsSameSong(*s.session.PlayingAs, artist, title)) {
			pos = *i
		}
	}
	if pos < 0 {
		for i, t := range q {
			if !ytmRsSameSong(t, artist, title) {
				continue
			}
			if pos >= 0 {
				return nil, false
			}
			pos = i
		}
	}
	if pos < 0 {
		return nil, false
	}
	if s.repeat == "one" {
		return nil, true
	}
	wraps := s.repeat == "all" && ytmRsSavedWhole(s.session, size)
	var out []upcomingTrack
	skippedVideos := 0
	for step := 1; step < size && len(out) < n; step++ {
		p := pos + step
		if p >= size {
			if !wraps {
				break
			}
			p -= size
		}
		t := q[p]
		if strings.TrimSpace(t.Title) == "" {
			continue
		}
		if s.playSongs && !s.showVideo && t.MusicVideo {
			skippedVideos++
			continue
		}
		u := upcomingTrack{artist: t.artist(), title: t.Title, album: t.albumName()}
		if t.Duration != nil {
			u.duration = *t.Duration
		}
		out = append(out, u)
	}
	if len(out) == 0 && skippedVideos > 0 {
		return nil, false
	}
	return out, true
}

// ytmRsSavedWhole:快照存的是不是整条队列:记的序号小于 50(从真开头存起),当前之后不满 150 首(存到了真末尾)。
// 没记序号时认不出,按不是算。
func ytmRsSavedWhole(s ytmRsSession, size int) bool {
	if s.Index == nil || *s.Index < 0 || *s.Index >= size {
		return false
	}
	return *s.Index < ytmRsSavedBefore && size-1-*s.Index < ytmRsSavedAfter
}

// ytmRsParseSettings:从 app.ron 原文取出会话快照、循环档、「放 MV 的歌曲版」和「显示视频」开关;认不出 ok=false。
func ytmRsParseSettings(raw string) (ytmRsSettings, bool) {
	m, ok := ronStringMap(raw)
	if !ok {
		return ytmRsSettings{}, false
	}
	var s ytmRsSettings
	text, has := m["session"]
	if !has || json.Unmarshal([]byte(text), &s.session) != nil {
		return ytmRsSettings{}, false
	}
	s.repeat = m["repeat"]
	s.playSongs = m["play_songs"] != "0"
	s.showVideo = m["show_video"] == "1"
	return s, true
}

func ytmRsReadSettings() (ytmRsSettings, bool) {
	dir := ytmRsDataDir()
	if dir == "" {
		return ytmRsSettings{}, false
	}
	path := filepath.Join(dir, "app.ron")
	raw, err := os.ReadFile(path)
	if err != nil {
		if !os.IsNotExist(err) {
			noteFileErr("read", path, err)
		}
		return ytmRsSettings{}, false
	}
	s, ok := ytmRsParseSettings(string(raw))
	if !ok {
		noteParserUnrecognized("ytmrs-session", "app.ron has no session in the expected shape")
	}
	return s, ok
}

// ytmRsUpcoming:ytm-rs 快照里当前这首后面的几首,见 ytmRsUpcomingFrom。
func ytmRsUpcoming(artist, title string, n int) ([]upcomingTrack, bool) {
	s, ok := ytmRsReadSettings()
	if !ok {
		return nil, false
	}
	return ytmRsUpcomingFrom(s, artist, title, n)
}

// ronStringMap:解析 eframe 存的那种 RON 表 `{ "键": "值", ... }`(键、值都是字符串,值里按 Rust 的写法转义,
// 含 `\u{…}`)。别的形状 ok=false。纯函数,单测覆盖。
func ronStringMap(raw string) (map[string]string, bool) {
	p := ronParser{s: raw}
	p.space()
	if !p.take('{') {
		return nil, false
	}
	out := map[string]string{}
	for {
		p.space()
		if p.take('}') {
			return out, true
		}
		k, ok := p.str()
		if !ok {
			return nil, false
		}
		p.space()
		if !p.take(':') {
			return nil, false
		}
		p.space()
		v, ok := p.str()
		if !ok {
			return nil, false
		}
		out[k] = v
		p.space()
		if p.take(',') {
			continue
		}
		p.space()
		if p.take('}') {
			return out, true
		}
		return nil, false
	}
}

type ronParser struct {
	s string
	i int
}

func (p *ronParser) space() {
	for p.i < len(p.s) && strings.IndexByte(" \t\r\n", p.s[p.i]) >= 0 {
		p.i++
	}
}

func (p *ronParser) take(c byte) bool {
	if p.i < len(p.s) && p.s[p.i] == c {
		p.i++
		return true
	}
	return false
}

func (p *ronParser) str() (string, bool) {
	if !p.take('"') {
		return "", false
	}
	var b strings.Builder
	for p.i < len(p.s) {
		c := p.s[p.i]
		switch c {
		case '"':
			p.i++
			return b.String(), true
		case '\\':
			if p.i+1 >= len(p.s) {
				return "", false
			}
			e := p.s[p.i+1]
			p.i += 2
			switch e {
			case 'n':
				b.WriteByte('\n')
			case 't':
				b.WriteByte('\t')
			case 'r':
				b.WriteByte('\r')
			case '0':
				b.WriteByte(0)
			case '\\', '"', '\'':
				b.WriteByte(e)
			case 'x':
				if p.i+2 > len(p.s) {
					return "", false
				}
				v, err := strconv.ParseUint(p.s[p.i:p.i+2], 16, 8)
				if err != nil {
					return "", false
				}
				b.WriteByte(byte(v))
				p.i += 2
			case 'u':
				end := strings.IndexByte(p.s[p.i:], '}')
				if !p.take('{') || end < 0 {
					return "", false
				}
				v, err := strconv.ParseUint(p.s[p.i:p.i+end-1], 16, 32)
				if err != nil {
					return "", false
				}
				b.WriteRune(rune(v))
				p.i += end
			default:
				return "", false
			}
		default:
			b.WriteByte(c)
			p.i++
		}
	}
	return "", false
}
