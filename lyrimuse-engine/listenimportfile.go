package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/csv"
	"encoding/json"
	"errors"
	"io"
	"log"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// 从文件导入 Last.fm 历史(`sync-listens -dir lfm2lb -file <路径>`):读用户自己下载的导出文件,交给 runListenImportFile
// 跟 ListenBrainz 已有的判重后补交。认两家导出站:lastfm.ghan.nl(含旧版 mainstream.ghan.nl)的 JSON / CSV,只认 uts
// (Unix 秒),utc_time 那一列只到分钟、不用;lastfmstats.com 的 JSON / 分号分隔 CSV,时刻是毫秒。
// Last.fm 官方数据导出的格式没见过实物,不认。见 12 章决策 171、179。

// listenImportMaxBytes:文件大小上限。ghan 的 JSON 每条约 1 KB(带封面链接),这个上限够二十多万次收听。
var listenImportMaxBytes int64 = 256 << 20

// 文件读不成时的原因(listenSyncOutcome.FileError),App 按它挑文案。
const (
	listenImportErrUnreadable   = "unreadable"
	listenImportErrTooLarge     = "too_large"
	listenImportErrUnrecognized = "unrecognized"
	listenImportErrLovedTracks  = "loved_tracks"
	listenImportErrEmpty        = "empty"
)

// listenImportFileStats:文件里有什么。Rows = 读到的行(条目)数,Listens = 能交的收听数(去掉下面三类之后)。
type listenImportFileStats struct {
	Format string `json:"format"`
	Rows   int    `json:"rows"`
	// Listens:有时刻、有歌手和曲名、文件内时刻不重复的收听。
	Listens int `json:"listens"`
	// NowPlaying:导出那一刻正在播放、还没有时刻的那一行。
	NowPlaying int `json:"nowPlaying"`
	// Invalid:没有时刻、时刻早于 ListenBrainz 收的下限(lbMinListenedAt)、缺歌手或曲名的。
	Invalid int `json:"invalid"`
	// Undated:Invalid 里歌手、曲名都有,只是没有时刻或时刻太早的。Last.fm 上没有日期的老收听导出来是 1970 年前后。
	Undated int `json:"undated"`
	// Duplicates:文件里跟前面某条同一秒的,只留第一条。
	Duplicates int `json:"duplicates"`
}

// lastfmExportName:导出里的歌手 / 专辑,可能是字符串,也可能是 {"#text"|"name", "mbid"}。ByName:对象里用的是 name 键
// (喜欢的歌曲导出那种写法)。
type lastfmExportName struct {
	Text   string
	MBID   string
	ByName bool
}

func (n *lastfmExportName) UnmarshalJSON(b []byte) error {
	b = bytes.TrimSpace(b)
	if len(b) == 0 || b[0] == 'n' {
		return nil
	}
	if b[0] == '"' {
		return json.Unmarshal(b, &n.Text)
	}
	var o struct {
		Text *string `json:"#text"`
		Name *string `json:"name"`
		MBID string  `json:"mbid"`
	}
	if err := json.Unmarshal(b, &o); err != nil {
		return err
	}
	switch {
	case o.Text != nil:
		n.Text = *o.Text
	case o.Name != nil:
		n.Text, n.ByName = *o.Name, true
	}
	n.MBID = o.MBID
	return nil
}

// lastfmExportUTS:uts 可能是字符串("1733900000")也可能是数字。解析不成为 0。
type lastfmExportUTS int64

func (u *lastfmExportUTS) UnmarshalJSON(b []byte) error {
	s := strings.Trim(strings.TrimSpace(string(b)), `"`)
	v, err := strconv.ParseInt(strings.TrimSpace(s), 10, 64)
	if err != nil {
		*u = 0
		return nil
	}
	*u = lastfmExportUTS(v)
	return nil
}

// lastfmExportTrack 是 user.getRecentTracks 回包里的一条(ghan 的 JSON 原样存的就是它)。Album 为 nil = 没有 album 键。
type lastfmExportTrack struct {
	Artist lastfmExportName  `json:"artist"`
	Album  *lastfmExportName `json:"album"`
	Name   string            `json:"name"`
	MBID   string            `json:"mbid"`
	Date   *struct {
		UTS lastfmExportUTS `json:"uts"`
	} `json:"date"`
	Attr struct {
		NowPlaying string `json:"nowplaying"`
	} `json:"@attr"`
}

// lastfmExportPage:JSON 里顶层(或顶层数组里)的一项:ghan 的一页 {"track":[…]}、整份回包 {"recenttracks":{"track":[…]}}、
// 喜欢的歌曲回包 {"lovedtracks":…}、lastfmstats 的整份 {"username":…,"scrobbles":[…]},或者直接是一条收听(有 name 键)。
type lastfmExportPage struct {
	Scrobbles    json.RawMessage `json:"scrobbles"`
	Track        json.RawMessage `json:"track"`
	RecentTracks *struct {
		Track json.RawMessage `json:"track"`
	} `json:"recenttracks"`
	LovedTracks json.RawMessage `json:"lovedtracks"`
	Name        *string         `json:"name"`
}

// lastfmstatsScrobble 是 lastfmstats.com JSON 导出里的一条。Date 是毫秒;AlbumID 是专辑的 MusicBrainz release MBID(可能为空)。
type lastfmstatsScrobble struct {
	Track   string          `json:"track"`
	Artist  string          `json:"artist"`
	Album   string          `json:"album"`
	AlbumID string          `json:"albumId"`
	Date    lastfmExportUTS `json:"date"`
}

// lastfmstatsMinMillis:毫秒时刻的下限(1e12,2001 年 9 月)。比它小的多半是秒,当成没有时刻:除以 1000 会落到 1970 年。
const lastfmstatsMinMillis = 1_000_000_000_000

// lastfmstatsSeconds 把 lastfmstats 的毫秒时刻换成 Unix 秒,不像毫秒的交回 0。
func lastfmstatsSeconds(ms int64) int64 {
	if ms < lastfmstatsMinMillis {
		return 0
	}
	return ms / 1000
}

// lastfmExportCollector 累计解析结果:按读到的先后,同一秒只留第一条。
type lastfmExportCollector struct {
	stats   listenImportFileStats
	seen    map[int64]bool
	listens []syncListen
	entries int
	withAlb int
	byName  int
	// loved:顶层是喜欢的歌曲回包({"lovedtracks":…})。
	loved bool
	// csvNoAlbums:ghan 写法的 CSV 有专辑列、有行,但每一行的专辑和专辑 MBID 都空。两家的喜欢的歌曲 CSV 表头跟收听记录
	// 一样、专辑两列恒空,只剩这一条能从内容上认出来。
	csvNoAlbums bool
}

func newLastfmExportCollector(format string) *lastfmExportCollector {
	return &lastfmExportCollector{stats: listenImportFileStats{Format: format}, seen: map[int64]bool{}}
}

func (c *lastfmExportCollector) add(uts int64, nowPlaying bool, l syncListen) {
	c.stats.Rows++
	l.Artist, l.Title, l.Album = strings.TrimSpace(l.Artist), strings.TrimSpace(l.Title), strings.TrimSpace(l.Album)
	switch {
	case nowPlaying:
		c.stats.NowPlaying++
	case l.Artist == "" || l.Title == "":
		c.stats.Invalid++
	case uts < lbMinListenedAt:
		c.stats.Invalid++
		c.stats.Undated++
	case c.seen[uts]:
		c.stats.Duplicates++
	default:
		c.seen[uts] = true
		l.UTS = uts
		c.listens = append(c.listens, l)
		c.stats.Listens++
	}
}

func (c *lastfmExportCollector) addJSONTrack(t lastfmExportTrack) {
	c.entries++
	if t.Album != nil {
		c.withAlb++
	}
	if t.Artist.ByName {
		c.byName++
	}
	var uts int64
	if t.Date != nil {
		uts = int64(t.Date.UTS)
	}
	l := syncListen{Artist: t.Artist.Text, Title: t.Name, TrackMBID: strings.TrimSpace(t.MBID),
		ArtistMBID: strings.TrimSpace(t.Artist.MBID)}
	if t.Album != nil {
		l.Album, l.ReleaseMBID = t.Album.Text, strings.TrimSpace(t.Album.MBID)
	}
	c.add(uts, strings.EqualFold(t.Attr.NowPlaying, "true") || t.Date == nil, l)
}

// addJSONTracks:track 可能是数组,也可能(只有一条时)是单个对象。
func (c *lastfmExportCollector) addJSONTracks(raw json.RawMessage) error {
	raw = bytes.TrimSpace(raw)
	if len(raw) == 0 || raw[0] == 'n' {
		return nil
	}
	if raw[0] == '{' {
		var t lastfmExportTrack
		if err := json.Unmarshal(raw, &t); err != nil {
			return err
		}
		c.addJSONTrack(t)
		return nil
	}
	var ts []lastfmExportTrack
	if err := json.Unmarshal(raw, &ts); err != nil {
		return err
	}
	for _, t := range ts {
		c.addJSONTrack(t)
	}
	return nil
}

// addLastfmstatsScrobbles:lastfmstats 的 scrobbles 数组。它的导出不带正在播放那一行,没有时刻的算无效。
func (c *lastfmExportCollector) addLastfmstatsScrobbles(raw json.RawMessage) error {
	var ss []lastfmstatsScrobble
	if err := json.Unmarshal(raw, &ss); err != nil {
		return err
	}
	for _, s := range ss {
		c.add(lastfmstatsSeconds(int64(s.Date)), false, syncListen{Artist: s.Artist, Title: s.Track, Album: s.Album,
			ReleaseMBID: strings.TrimSpace(s.AlbumID)})
	}
	return nil
}

// addJSONItem 认顶层数组里的一项:一个对象(见 addJSONObject),或者 mainstream.ghan.nl 那种一页收听组成的数组
// ([[track,…],[track,…]],里面每一项都得是带 name 键的收听)。认不出交回 false。
func (c *lastfmExportCollector) addJSONItem(raw json.RawMessage) (bool, error) {
	raw = bytes.TrimSpace(raw)
	if len(raw) == 0 || raw[0] != '[' {
		return c.addJSONObject(raw)
	}
	var items []json.RawMessage
	if err := json.Unmarshal(raw, &items); err != nil {
		return false, err
	}
	for _, it := range items {
		var p lastfmExportPage
		if err := json.Unmarshal(it, &p); err != nil || p.Name == nil {
			return false, err
		}
		known, err := c.addJSONObject(it)
		if err != nil || !known {
			return false, err
		}
	}
	return true, nil
}

// addJSONObject 认一个对象(见 lastfmExportPage),认不出交回 false。
func (c *lastfmExportCollector) addJSONObject(raw json.RawMessage) (bool, error) {
	var p lastfmExportPage
	if err := json.Unmarshal(raw, &p); err != nil {
		return false, err
	}
	switch {
	case len(p.LovedTracks) > 0:
		c.loved = true
		return true, nil
	case p.Scrobbles != nil:
		return true, c.addLastfmstatsScrobbles(p.Scrobbles)
	case p.RecentTracks != nil:
		return true, c.addJSONTracks(p.RecentTracks.Track)
	case p.Track != nil:
		return true, c.addJSONTracks(p.Track)
	case p.Name != nil:
		var t lastfmExportTrack
		if err := json.Unmarshal(raw, &t); err != nil {
			return false, err
		}
		c.addJSONTrack(t)
		return true, nil
	}
	return false, nil
}

// parseLastfmExportFile 读一份导出文件,交回能交的收听(文件里的先后)、统计和读不成的原因(见上面几个常量,空 = 读成了)。
func parseLastfmExportFile(path string) ([]syncListen, listenImportFileStats, string) {
	f, err := os.Open(path)
	if err != nil {
		noteFileErr("read", path, err)
		return nil, listenImportFileStats{}, listenImportErrUnreadable
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		noteFileErr("read", path, err)
		return nil, listenImportFileStats{}, listenImportErrUnreadable
	}
	if info.IsDir() {
		return nil, listenImportFileStats{}, listenImportErrUnreadable
	}
	if info.Size() > listenImportMaxBytes {
		return nil, listenImportFileStats{}, listenImportErrTooLarge
	}
	name := strings.ToLower(filepath.Base(path))
	if strings.HasPrefix(name, "lovedtracks") {
		return nil, listenImportFileStats{}, listenImportErrLovedTracks
	}
	return parseLastfmExportNamed(io.LimitReader(f, listenImportMaxBytes), name)
}

// listenExportNamedAsListens:文件名还是导出站给的收听记录名(ghan 的 recenttracks-…、mainstream 的 scrobbles-…)。
// 这时专辑全空的 CSV 也照收听读,不当喜欢的歌曲。
func listenExportNamedAsListens(name string) bool {
	return strings.Contains(name, "recenttracks") || strings.HasPrefix(name, "scrobbles")
}

func parseLastfmExport(r io.Reader) ([]syncListen, listenImportFileStats, string) {
	return parseLastfmExportNamed(r, "")
}

// parseLastfmExportNamed:name 是小写的文件名(没有就空),只用来放行专辑全空的收听记录 CSV。
func parseLastfmExportNamed(r io.Reader, name string) ([]syncListen, listenImportFileStats, string) {
	br := bufio.NewReaderSize(r, 64<<10)
	if bom, _ := br.Peek(3); bytes.Equal(bom, []byte{0xEF, 0xBB, 0xBF}) {
		_, _ = br.Discard(3)
	}
	var first byte
	for {
		b, err := br.ReadByte()
		if err != nil {
			return nil, listenImportFileStats{}, listenImportErrEmpty
		}
		if b != ' ' && b != '\t' && b != '\r' && b != '\n' {
			first = b
			_ = br.UnreadByte()
			break
		}
	}
	var c *lastfmExportCollector
	var ok bool
	if first == '[' || first == '{' {
		c, ok = parseLastfmExportJSON(br, first)
	} else {
		c, ok = parseLastfmExportCSV(br)
	}
	if !ok {
		return nil, listenImportFileStats{}, listenImportErrUnrecognized
	}
	// 喜欢的歌曲导出:条目的歌手用 name 键、都没有 album 键,或者 CSV 的专辑两列全空。时刻是点喜欢的那一刻,不是收听。
	if c.loved || (c.entries > 0 && c.withAlb == 0 && c.byName > 0) || (c.csvNoAlbums && !listenExportNamedAsListens(name)) {
		return nil, c.stats, listenImportErrLovedTracks
	}
	if c.stats.Listens == 0 {
		return nil, c.stats, listenImportErrEmpty
	}
	return c.listens, c.stats, ""
}

// parseLastfmExportJSON 顶层是数组时一项一项解,不把整份读进内存。
func parseLastfmExportJSON(r io.Reader, first byte) (*lastfmExportCollector, bool) {
	c := newLastfmExportCollector("json")
	if first == '{' {
		raw, err := io.ReadAll(r)
		if err != nil {
			return nil, false
		}
		known, err := c.addJSONItem(raw)
		return c, err == nil && known
	}
	dec := json.NewDecoder(r)
	if tok, err := dec.Token(); err != nil || tok != json.Delim('[') {
		return nil, false
	}
	for dec.More() {
		var raw json.RawMessage
		if err := dec.Decode(&raw); err != nil {
			return nil, false
		}
		known, err := c.addJSONItem(raw)
		if err != nil || !known {
			return nil, false
		}
	}
	if _, err := dec.Token(); err != nil {
		return nil, false
	}
	return c, true
}

// csvHeaderComma:表头那一行里分号比逗号多就按分号分(lastfmstats),否则按逗号。
func csvHeaderComma(br *bufio.Reader) rune {
	head, _ := br.Peek(4096)
	if i := bytes.IndexByte(head, '\n'); i >= 0 {
		head = head[:i]
	}
	if bytes.Count(head, []byte{';'}) > bytes.Count(head, []byte{','}) {
		return ';'
	}
	return ','
}

// parseLastfmExportCSV 按表头取列(不分大小写,去掉 # 之后的部分:lastfmstats 写的是 Date#<用户名>),必须有 artist、track,
// 时刻列二选一:uts(Unix 秒,ghan)优先,没有就用 date(毫秒,lastfmstats)。uts 和 utc_time 都空的那一行是正在播放。
// 用 date 列时一行像毫秒的都没有就算认不出(别家写成日期文字的 date 列)。
func parseLastfmExportCSV(br *bufio.Reader) (*lastfmExportCollector, bool) {
	cr := csv.NewReader(br)
	cr.Comma = csvHeaderComma(br)
	cr.LazyQuotes = true
	cr.FieldsPerRecord = -1
	header, err := cr.Read()
	if err != nil {
		return nil, false
	}
	col := map[string]int{}
	for i, h := range header {
		h = strings.ToLower(strings.TrimSpace(h))
		if j := strings.IndexByte(h, '#'); j > 0 {
			h = strings.TrimSpace(h[:j])
		}
		if _, dup := col[h]; !dup {
			col[h] = i
		}
	}
	for _, need := range []string{"artist", "track"} {
		if _, ok := col[need]; !ok {
			return nil, false
		}
	}
	_, hasUTS := col["uts"]
	_, hasDate := col["date"]
	if !hasUTS && !hasDate {
		return nil, false
	}
	_, hasAlbum := col["album"]
	withAlbum, msDates := 0, 0
	c := newLastfmExportCollector("csv")
	for {
		rec, err := cr.Read()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, false
		}
		get := func(name string) string {
			if i, ok := col[name]; ok && i < len(rec) {
				return strings.TrimSpace(rec[i])
			}
			return ""
		}
		release := get("album_mbid")
		if release == "" {
			release = get("albumid")
		}
		if get("album") != "" || release != "" {
			withAlbum++
		}
		l := syncListen{Artist: get("artist"), Title: get("track"), Album: get("album"), TrackMBID: get("track_mbid"),
			ArtistMBID: get("artist_mbid"), ReleaseMBID: release}
		if !hasUTS {
			ms, _ := strconv.ParseInt(get("date"), 10, 64)
			uts := lastfmstatsSeconds(ms)
			if uts > 0 {
				msDates++
			}
			c.add(uts, false, l)
			continue
		}
		rawUTS := get("uts")
		uts, _ := strconv.ParseInt(rawUTS, 10, 64)
		c.add(uts, rawUTS == "" && get("utc_time") == "", l)
	}
	if !hasUTS && c.stats.Rows > 0 && msDates == 0 {
		return nil, false
	}
	c.csvNoAlbums = hasUTS && hasAlbum && c.stats.Rows > 0 && withAlbum == 0
	return c, true
}

// listenImportLBMaxPages:从文件导入时读 ListenBrainz 最多翻几页(一页 1000 条)。读到上限还没读到文件最早那一刻就停手,
// 不按读到的那一截判重(截掉的那段会被当成 ListenBrainz 上没有、整段重交)。
var listenImportLBMaxPages = 2000

// listenImportLBSlack:读 ListenBrainz 时在文件的时间范围两头各多读这么多秒,判重的近邻档、曲长偏移档要看到边上的。
// 曲长偏移在曲名同族那一轮容得下中途暂停 listenSyncEndShiftPause,文件里最晚那首在 ListenBrainz 上的播完时刻最晚到
// 曲长 + 暂停之后,所以在一首歌的余量上再加暂停容差。
const listenImportLBSlack = listenSyncEndShiftLookback + listenSyncEndShiftPause

// runListenImportFile:从 Last.fm 导出文件补交进 ListenBrainz。判重同 sync-listens lfm2lb(planListenSync:同一秒、曲长偏移、
// 近邻三档两轮认领,本机自己交过的、在路上的、台账里的不交),交法同 submitToLB(import,分批,交成功的记进台账)。不读 Last.fm
// 账号,只要求 ListenBrainz 连着;ListenBrainz 网站开着 Last.fm 导入时停手。不记 runs[lfm2lb]:那是自动同步算窗口用的。
func runListenImportFile(ctx context.Context, t listenSyncTarget, o listenSyncOptions, now time.Time) listenSyncOutcome {
	out := listenSyncOutcome{Dir: listenSyncLFMToLB}
	defer clearListenSyncProgress()
	listens, stats, ferr := parseLastfmExportFile(o.File)
	if ferr != "" {
		out.FileError = ferr
		if stats.Rows > 0 {
			out.File = &stats
		}
		return out
	}
	out.File = &stats
	if t.lbUser == "" || t.lbToken == "" {
		out.Blocked = listenSyncBlockedNotConnected
		return out
	}
	linked, err := t.lbServicesHasLastfm(ctx)
	switch {
	case err != nil:
		out.ServicesUnknown = true
		infoFailf("listen import: cannot check listenbrainz services: %v", err)
	case linked:
		out.Blocked = listenSyncBlockedLBImport
		return out
	}
	oldest, newest := listens[0].UTS, listens[0].UTS
	for _, l := range listens {
		oldest, newest = min(oldest, l.UTS), max(newest, l.UTS)
	}
	out.From, out.To = oldest, newest
	lb, complete, err := t.lbListensPaged(ctx, oldest-listenImportLBSlack, min(now.Unix(), newest+listenImportLBSlack),
		listenImportLBMaxPages, writeListenImportReadProgress)
	switch {
	case err != nil:
		warnf("listen import: cannot read listenbrainz: %v", err)
		out.AbortedReason = listenImportAbortReason(ctx, errors.New("listenbrainz unavailable"))
		return out
	case !complete:
		// 原因串跟 App 的 ListenImportRules.historyTooLongReason 同步改。
		out.AbortedReason = "listenbrainz history too long"
		return out
	}
	plan := planListenSync(listenSyncPlanInput{Dir: listenSyncLFMToLB, From: listens, To: lb, ToReadable: true,
		Excl: listenSyncExclusionsFor(listenSyncLFMToLB, now), Now: now})
	send := plan.Send
	out.Eligible, out.Matched, out.Excluded, out.InFlight = len(send), plan.Matched, plan.Excluded, plan.InFlight
	out.Selected, out.Remaining = len(send), len(send)
	if len(send) > 0 {
		out.Oldest, out.Newest = send[0].UTS, send[len(send)-1].UTS
	}
	slogListenSyncPlan("file", plan)
	if o.DryRun {
		if o.List {
			out.Items = send
		}
		return out
	}
	if len(send) == 0 {
		return out
	}
	writeListenSyncProgress(listenSyncLFMToLB, len(send), 0)
	t.rawNames = true
	if err := t.submitToLB(ctx, send, &out, now); err != nil {
		out.AbortedReason = listenImportAbortReason(ctx, err)
	}
	log.Printf("listen import: rows=%d listens=%d undated=%d eligible=%d accepted=%d rejected=%d remaining=%d error=%q",
		stats.Rows, stats.Listens, stats.Undated, out.Eligible, out.Accepted, out.Rejected, out.Remaining, out.AbortedReason)
	return out
}

// listenImportAbortReason:用户点了停止(ctx 被取消)时报 cancelled,不报取消掐断的那个请求的错。
func listenImportAbortReason(ctx context.Context, err error) string {
	if errors.Is(ctx.Err(), context.Canceled) {
		return "cancelled"
	}
	return err.Error()
}

// writeListenImportReadProgress:读 ListenBrainz 那一段的进度(Phase "read",Done = 读到的条数)。
func writeListenImportReadProgress(read int) {
	if listenSyncProgressPath == "" {
		return
	}
	b, err := json.Marshal(listenSyncProgress{Dir: listenSyncLFMToLB, Done: read, Phase: lbBackfillPhaseRead})
	if err != nil {
		return
	}
	_ = writeFileAtomic(listenSyncProgressPath, b)
}
