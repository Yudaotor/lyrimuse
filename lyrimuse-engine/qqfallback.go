package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	neturl "net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
)

// ---- QQ 各接口的备用 ----
//
// QQ 这一源的每个接口都至少有两条路,前一条没问成就走下一条;一直挂着的那条由出站闸的接口熔断
// 跳过(hostguard.go),不会每次都白打。两层备用:
//   - 同一个接口的备用主机:网页接口挂在 qqWebHosts 这几个主机上,客户端网关挂在 qqMusicuHosts
//     这几个主机上。单个主机上的单个接口会单独下线,同主机别的接口照常(docs/features/09 第 84 条)。
//   - 另一套后端:网页接口(一个功能一个地址)和客户端网关(musicu.fcg,QQ 客户端自己用的统一
//     入口)互为备用。
//
// 只有「没问成」才换下一条:传输失败、非 200、解不开、拒绝码。接口正常答了(哪怕是查无结果)
// 就停,同一个问题不去问第二遍。
//
// 各接口的备用链:
//   - 搜歌:client_search_cp(qqClientSearchBases)→ 网关搜索
//   - smartbox:qqWebHosts;专辑分类再退到网关的专辑搜索;歌手联想只换主机(见 qqSingerSuggestionsAt)
//   - 单曲详情:fcg_play_single_song(qqWebHosts)→ 网关 get_song_detail_yqq
//   - 整行歌词:fcg_query_lyric_new(qqWebHosts)→ 网关 GetPlayLyricInfo(不加密)
//   - 专辑曲目表:网关 GetAlbumSongList → fcg_v8_album_info_cp(qqWebHosts)
//   - 逐字歌词 / 译文 / 罗马音:网关 GetPlayLyricInfo(要匿名会话)→ lyric_download.fcg(qqWebHosts,见 qqLyricDownload)
//   - 匿名会话:只有网关这一套,换 qqMusicuHosts 的主机
//
// 主机和字段都逐个实测过,响应结构各主机一致,实测记录见 docs/features/09 第 87 条,lyric_download 见第 144 条。

var (
	qqWebHosts    = []string{"c.y.qq.com", "shc.y.qq.com", "i.y.qq.com"}
	qqMusicuHosts = []string{"u.y.qq.com", "u6.y.qq.com", "shu.y.qq.com"}
)

// errQQNotReached:这次没问成(不是「查无」)。
var errQQNotReached = errors.New("qq: not reached")

// qqLastFailure:这个进程里 QQ 最近一次认出来的专属失败原因(稳定代码,见 lyricsourcefailure.go),给 qqProvider.DiagnosedFailure。
// 应答体里的拒绝码(qqReportRejected)置成 qq_rejected,之后任何一个接口正常答了(qqReportAccepted)就清掉。传输层失败
// 不记这里,那是通用原因(sourcebreaker.go)。见 09 章决策 419。
var (
	qqLastFailureMu sync.Mutex
	qqLastFailure   string
)

func qqSetLastFailureReason(reason string) {
	qqLastFailureMu.Lock()
	qqLastFailure = reason
	qqLastFailureMu.Unlock()
}

func qqLastFailureReasonNow() string {
	qqLastFailureMu.Lock()
	defer qqLastFailureMu.Unlock()
	return qqLastFailure
}

// qqReportRejected:QQ 某个接口回了 200、应答体里是拒绝码(风控、参数错这一类,不是查无)。记进接口熔断,
// 失败原因记成 qq_rejected。
func qqReportRejected(u *neturl.URL) {
	reportEndpointRejected(u)
	qqSetLastFailureReason(lyricFailureReasonQQRejected)
}

// qqReportAccepted:QQ 某个接口正常答了(含查无)。清掉接口熔断的拒绝计数和 qq_rejected。
func qqReportAccepted(u *neturl.URL) {
	reportEndpointAccepted(u)
	qqSetLastFailureReason("")
}

// qqRound:一首歌这一轮 QQ 请求共用的记录(withQQRound 挂在 ctx 上)。offline:某个请求在它的每个主机上都是传输层失败
// (doHTTPTracked 交的 loggedTransportError:DNS 解析不出、连不上、超时),多半是网络断了,这一轮剩下的 QQ 请求不再发,直接交
// errQQRoundOffline。服务器答了非 200、只有部分主机连不上、出站闸拦下、ctx 被取消都不算。见 09 章决策 419。
type qqRound struct{ offline atomic.Bool }

type qqRoundKey struct{}

var errQQRoundOffline = errors.New("qq: every host failed at the transport layer earlier in this round")

// withQQRound:ctx 上还没有这一轮的记录时挂一份新的;外层已经挂了就共用外层那份。
func withQQRound(ctx context.Context) context.Context {
	if qqRoundFrom(ctx) != nil {
		return ctx
	}
	return context.WithValue(ctx, qqRoundKey{}, &qqRound{})
}

func qqRoundFrom(ctx context.Context) *qqRound {
	r, _ := ctx.Value(qqRoundKey{}).(*qqRound)
	return r
}

// qqRoundSkip:这一轮已经判成断网时交 errQQRoundOffline,请求别发。
func qqRoundSkip(ctx context.Context) error {
	if r := qqRoundFrom(ctx); r != nil && r.offline.Load() {
		return errQQRoundOffline
	}
	return nil
}

// qqRoundNote:一个请求在 hosts 个主机上都没问成,其中 transportFailures 个是传输层失败。全是传输层失败就把这一轮记成断网。
func qqRoundNote(ctx context.Context, transportFailures, hosts int) {
	r := qqRoundFrom(ctx)
	if r == nil || hosts == 0 || transportFailures < hosts || ctx.Err() != nil {
		return
	}
	if r.offline.CompareAndSwap(false, true) {
		log.Printf("qq: every host failed at the transport layer, skipping the rest of this round's requests")
	}
}

func qqIsTransportFailure(err error) bool {
	return err != nil && errors.As(err, new(loggedTransportError))
}

// qqTryHosts 按顺序对每个主机调 try,语义同 tryEach。try 只在没问成时返回错误,接口正常答了(包括查无)要返回 nil;传输层失败
// 要把 doHTTPTracked 交的错误原样返回(qqRoundNote 靠它认断网)。这一轮已判断网时一个都不试。
func qqTryHosts(ctx context.Context, hosts []string, try func(host string) error) error {
	if err := qqRoundSkip(ctx); err != nil {
		return err
	}
	transport := 0
	err := tryEach(ctx, hosts, func(host string) error {
		err := try(host)
		if qqIsTransportFailure(err) {
			transport++
		}
		return err
	})
	if err != nil {
		qqRoundNote(ctx, transport, len(hosts))
	}
	return err
}

// qqSearchComm:网关搜索要用桌面客户端这组公共参数,拿 qqCommBase(手机版)去调会回 request.code
// 2001(实测)。
var qqSearchComm = map[string]any{"ct": "19", "cv": "1859"}

// qqMusicuSearchSongs 走客户端网关搜歌,结果字段跟 client_search_cp(new_json=1)同形,归一方式
// 共用 qqClientSearchItems。
func qqMusicuSearchSongs(ctx context.Context, query string) ([]qqSearchItem, error) {
	data, err := qqMusicuPost(ctx, "DoSearchForQQMusicDesktop", "music.search.SearchCgiService", map[string]any{
		"query": query, "num_per_page": qqSearchLimit, "page_num": 1, "search_type": 0,
	}, qqSearchComm)
	if err != nil {
		return nil, err
	}
	var out struct {
		Body struct {
			Song json.RawMessage `json:"song"`
		} `json:"body"`
	}
	if err := json.Unmarshal(data, &out); err != nil {
		return nil, err
	}
	var resp qqClientSearchResp
	if len(out.Body.Song) > 0 {
		if err := json.Unmarshal(out.Body.Song, &resp.Data.Song); err != nil {
			return nil, err
		}
	}
	return qqClientSearchItems(resp), nil
}

// qqMusicuSearchAlbums 走客户端网关的专辑搜索(search_type 2),归一成 smartbox 专辑分类的条目形状。
func qqMusicuSearchAlbums(ctx context.Context, query string) ([]qqSmartboxItem, error) {
	data, err := qqMusicuPost(ctx, "DoSearchForQQMusicDesktop", "music.search.SearchCgiService", map[string]any{
		"query": query, "num_per_page": qqSearchLimit, "page_num": 1, "search_type": 2,
	}, qqSearchComm)
	if err != nil {
		return nil, err
	}
	var out struct {
		Body struct {
			Album struct {
				List []struct {
					AlbumMID   string `json:"albumMID"`
					AlbumName  string `json:"albumName"`
					SingerName string `json:"singerName"`
				} `json:"list"`
			} `json:"album"`
		} `json:"body"`
	}
	if err := json.Unmarshal(data, &out); err != nil {
		return nil, err
	}
	items := make([]qqSmartboxItem, 0, len(out.Body.Album.List))
	for _, a := range out.Body.Album.List {
		items = append(items, qqSmartboxItem{Mid: a.AlbumMID, Name: a.AlbumName, Singer: a.SingerName})
	}
	return items, nil
}

// qqMusicuLineLyric 走客户端网关取整行歌词(crypt=0,正文 base64)。只给歌词或纯音乐结论,不下
// 「这首歌没词」的结论:那条判据(trackFoundNoLyrics)只按网页接口的实测形态定过。answered:网关答了(哪怕正文是空的)。
func qqMusicuLineLyric(ctx context.Context, mid string) (_ qqLyricResult, answered bool) {
	data, err := qqMusicuPost(ctx, "GetPlayLyricInfo", "music.musichallSong.PlayLyricInfo", map[string]any{
		"songMID": mid, "crypt": 0, "qrc": 0, "trans": 0, "roma": 0, "type": 0, "ct": 19, "cv": 2111,
	}, qqCommBase)
	if err != nil {
		return qqLyricResult{}, false
	}
	var out struct {
		Lyric string `json:"lyric"`
	}
	if err := json.Unmarshal(data, &out); err != nil {
		return qqLyricResult{}, false
	}
	if out.Lyric == "" {
		return qqLyricResult{}, true
	}
	lyric := out.Lyric
	if dec, err := base64.StdEncoding.DecodeString(lyric); err == nil {
		lyric = string(dec)
	}
	if isInstrumentalPlaceholderLyric(lyric) {
		return qqLyricResult{instrumental: true}, true
	}
	if isTimedLRC(lyric) {
		return qqLyricResult{lrc: lyric}, true
	}
	return qqLyricResult{plain: untimedLyricsText(lyric)}, true
}

// qqAlbumSongsWeb 是网页版专辑接口(fcg_v8_album_info_cp),给 qqAlbumSongs 的网关那条当备用。
func qqAlbumSongsWeb(ctx context.Context, albumMid string) ([]qqAlbumSong, error) {
	var songs []qqAlbumSong
	err := qqTryHosts(ctx, qqWebHosts, func(host string) error {
		got, err := qqAlbumSongsWebAt(ctx, host, albumMid)
		if err == nil {
			songs = got
		}
		return err
	})
	return songs, err
}

// qqAlbumNotFoundCode:fcg_v8_album_info_cp 对没有这张专辑回的 code(实测不存在的 mid、乱写的参数都是它),算答了、没有曲目。
const qqAlbumNotFoundCode = 1101

func qqAlbumSongsWebAt(ctx context.Context, host, albumMid string) ([]qqAlbumSong, error) {
	u := "https://" + host + "/v8/fcg-bin/fcg_v8_album_info_cp.fcg?format=json&albummid=" + neturl.QueryEscape(albumMid)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Referer", "https://y.qq.com/")
	req.Header.Set("User-Agent", qqUA)
	resp, err := doHTTPTracked(lyricHTTPClient(qqHTTPTimeout), req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("album_info_cp status %d", resp.StatusCode)
	}
	var out struct {
		Code int `json:"code"`
		Data struct {
			List []struct {
				SongMid  string  `json:"songmid"`
				SongName string  `json:"songname"`
				Interval float64 `json:"interval"`
				Singer   []struct {
					Name string `json:"name"`
				} `json:"singer"`
			} `json:"list"`
		} `json:"data"`
	}
	if err := decodeLyricSourceJSON(req, resp, qqResponseMaxBytes, &out); err != nil {
		return nil, err
	}
	if out.Code == qqAlbumNotFoundCode {
		return nil, nil
	}
	if out.Code != 0 {
		return nil, fmt.Errorf("album_info_cp code %d", out.Code)
	}
	songs := make([]qqAlbumSong, 0, len(out.Data.List))
	for _, s := range out.Data.List {
		if s.SongMid == "" || s.SongName == "" {
			continue
		}
		var singers []string
		for _, sg := range s.Singer {
			if sg.Name != "" {
				singers = append(singers, sg.Name)
			}
		}
		singer := ""
		if len(singers) > 0 {
			singer = singers[0]
		}
		songs = append(songs, qqAlbumSong{mid: s.SongMid, name: s.SongName, singer: singer, singers: singers, interval: s.Interval})
	}
	return songs, nil
}

var (
	qqAlbumNameMu    sync.Mutex
	qqAlbumNameCache = map[string]string{}
)

// qqAlbumName 按专辑 mid 取它在 QQ 上的专辑名(网页版专辑接口 fcg_v8_album_info_cp 的 data.name),按 mid 缓存。
// 没问成返回错误、不缓存;问成了、QQ 答查无(code 非 0,不存在的 mid 实测回 1101)或没给名字返回空串,同样缓存。
// 给后台补封面补存量 QQ 封面的 cover_album 用(coverSweepNameQQCoverAlbums)。
func qqAlbumName(ctx context.Context, albumMid string) (string, error) {
	if albumMid == "" {
		return "", nil
	}
	qqAlbumNameMu.Lock()
	name, ok := qqAlbumNameCache[albumMid]
	qqAlbumNameMu.Unlock()
	if ok {
		return name, nil
	}
	err := qqTryHosts(ctx, qqWebHosts, func(host string) error {
		got, err := qqAlbumNameWebAt(ctx, host, albumMid)
		if err == nil {
			name = got
		}
		return err
	})
	if err != nil {
		return "", err
	}
	qqAlbumNameMu.Lock()
	qqAlbumNameCache[albumMid] = name
	qqAlbumNameMu.Unlock()
	return name, nil
}

func qqAlbumNameWebAt(ctx context.Context, host, albumMid string) (string, error) {
	u := "https://" + host + "/v8/fcg-bin/fcg_v8_album_info_cp.fcg?format=json&albummid=" + neturl.QueryEscape(albumMid)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("Referer", "https://y.qq.com/")
	req.Header.Set("User-Agent", qqUA)
	resp, err := doHTTPTracked(lyricHTTPClient(qqHTTPTimeout), req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("album_info_cp status %d", resp.StatusCode)
	}
	var out struct {
		Code int `json:"code"`
		Data struct {
			Name string `json:"name"`
		} `json:"data"`
	}
	if err := decodeLyricSourceJSON(req, resp, qqResponseMaxBytes, &out); err != nil {
		return "", err
	}
	if out.Code != 0 {
		return "", nil
	}
	return strings.TrimSpace(out.Data.Name), nil
}

// ---- 单曲详情 ----
//
// 专辑名、封面、歌手 mid、数字 songID、官方时长、语种都出自同一条单曲详情,按 mid 缓存一份,
// qqSongAlbum / qqSongCoverAndSinger / qqSongCatalogMids / qqSongMetaByMid 都从这里取。

type qqSongDetailSinger struct {
	mid, name string
}

type qqSongDetailInfo struct {
	id        int64
	interval  float64
	language  int
	albumMid  string
	albumName string
	singers   []qqSongDetailSinger
}

// qqSongDetailRow 是网页接口 data[0] 与网关 track_info 共同的字段(两边同名,实测)。
type qqSongDetailRow struct {
	ID       int64   `json:"id"`
	Interval float64 `json:"interval"`
	Language int     `json:"language"`
	Album    struct {
		Mid  string `json:"mid"`
		Name string `json:"name"`
	} `json:"album"`
	Singer []struct {
		Mid  string `json:"mid"`
		Name string `json:"name"`
	} `json:"singer"`
}

func (r qqSongDetailRow) info() qqSongDetailInfo {
	d := qqSongDetailInfo{id: r.ID, interval: r.Interval, language: r.Language, albumMid: r.Album.Mid, albumName: r.Album.Name}
	for _, s := range r.Singer {
		d.singers = append(d.singers, qqSongDetailSinger{mid: s.Mid, name: s.Name})
	}
	return d
}

var (
	qqSongDetailMu    sync.Mutex
	qqSongDetailCache = map[string]qqSongDetailInfo{}
)

// qqSongDetailCached:qqSongDetail 这一进程里已经取到过的那份,没有就是 ok=false,不发请求。
func qqSongDetailCached(mid string) (qqSongDetailInfo, bool) {
	qqSongDetailMu.Lock()
	defer qqSongDetailMu.Unlock()
	v, ok := qqSongDetailCache[mid]
	return v, ok
}

// qqSongDetail 取一首歌的单曲详情:网页接口(几个主机)→ 客户端网关。ok=false 是没取到(没问成,或
// 接口答了但没有这首)。只缓存取到了的。
func qqSongDetail(ctx context.Context, mid string) (qqSongDetailInfo, bool) {
	if mid == "" {
		return qqSongDetailInfo{}, false
	}
	qqSongDetailMu.Lock()
	if v, ok := qqSongDetailCache[mid]; ok {
		qqSongDetailMu.Unlock()
		return v, true
	}
	qqSongDetailMu.Unlock()

	var row qqSongDetailRow
	found := false
	err := qqTryHosts(ctx, qqWebHosts, func(host string) error {
		r, ok, err := qqSongDetailWebAt(ctx, host, mid)
		if err == nil {
			row, found = r, ok
		}
		return err
	})
	if err != nil {
		// 网页接口几个主机都没问成:退到客户端网关。
		data, merr := qqMusicuPost(ctx, "get_song_detail_yqq", "music.pf_song_detail_svr", map[string]any{
			"song_mid": mid, "song_type": 0,
		}, qqCommBase)
		if merr == nil {
			var out struct {
				TrackInfo qqSongDetailRow `json:"track_info"`
			}
			if json.Unmarshal(data, &out) == nil {
				row, found = out.TrackInfo, out.TrackInfo.ID != 0 || out.TrackInfo.Album.Mid != ""
			}
		}
	}
	if !found {
		return qqSongDetailInfo{}, false
	}
	d := row.info()
	qqSongDetailMu.Lock()
	qqSongDetailCache[mid] = d
	qqSongDetailMu.Unlock()
	if d.id != 0 {
		qqSongMetaMu.Lock()
		qqSongMetaCache[mid] = qqSongMeta{id: d.id, interval: d.interval, language: d.language}
		qqSongMetaMu.Unlock()
	}
	return d, true
}

// qqSongDetailWebAt:err 非 nil 是没问成;ok=false、err=nil 是接口答了但没有这首。
func qqSongDetailWebAt(ctx context.Context, host, mid string) (qqSongDetailRow, bool, error) {
	u := "https://" + host + "/v8/fcg-bin/fcg_play_single_song.fcg?format=json&platform=yqq&inCharset=utf8&outCharset=utf-8&songmid=" + neturl.QueryEscape(mid)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return qqSongDetailRow{}, false, err
	}
	req.Header.Set("Referer", "https://y.qq.com/")
	req.Header.Set("User-Agent", qqUA)
	resp, err := doHTTPTracked(lyricHTTPClient(qqHTTPTimeout), req)
	if err != nil {
		return qqSongDetailRow{}, false, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return qqSongDetailRow{}, false, fmt.Errorf("single_song status %d", resp.StatusCode)
	}
	var out struct {
		Data []qqSongDetailRow `json:"data"`
	}
	if err := decodeLyricSourceJSON(req, resp, qqResponseMaxBytes, &out); err != nil {
		return qqSongDetailRow{}, false, err
	}
	if len(out.Data) == 0 {
		return qqSongDetailRow{}, false, nil
	}
	return out.Data[0], true, nil
}

// lyric_download.fcg 的应答是包在注释里的类 XML(有 `<miniversion="1" />` 这种写法,不是合法 XML),只按标签名抠 CDATA。
var (
	qqLyricDownloadResultRe  = regexp.MustCompile(`<result>(-?\d+)</result>`)
	qqLyricDownloadContentRe = regexp.MustCompile(`(?s)<content(?:\s[^>]*)?><!\[CDATA\[(.*?)\]\]></content>`)
	qqLyricDownloadTransRe   = regexp.MustCompile(`(?s)<contentts(?:\s[^>]*)?><!\[CDATA\[(.*?)\]\]></contentts>`)
	qqLyricDownloadRomaRe    = regexp.MustCompile(`(?s)<contentroma(?:\s[^>]*)?><!\[CDATA\[(.*?)\]\]></contentroma>`)
)

// qqLyricDownload 是逐字 / 译文 / 罗马音的第二条路:网页接口 lyric_download.fcg(qqWebHosts 上同路径),按数字
// songID 取,不要匿名会话。原文段是加密的 QRC(没有逐字的歌给的是明文纯文本,只给 plainOnly 用),译文段是明文 LRC,
// 罗马音段是加密的;三段跟网关 GetPlayLyricInfo 那一份相同。拿不到返回零值。answered:有一个主机答了(含查无此曲)。
func qqLyricDownload(ctx context.Context, songID int64) (_ qqQRCResult, answered bool) {
	var res qqQRCResult
	err := qqTryHosts(ctx, qqWebHosts, func(host string) error {
		r, err := qqLyricDownloadAt(ctx, host, songID)
		if err == nil {
			res = r
		}
		return err
	})
	return res, err == nil
}

// qqLyricDownloadAt:<result> 是 0(有)或 -1(查无此曲)算答了,别的值算拒绝;没有这个标签算没问成。
func qqLyricDownloadAt(ctx context.Context, host string, songID int64) (qqQRCResult, error) {
	form := neturl.Values{"version": {"15"}, "miniversion": {"82"}, "lrctype": {"4"}, "musicid": {strconv.FormatInt(songID, 10)}}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://"+host+"/qqmusic/fcgi-bin/lyric_download.fcg", strings.NewReader(form.Encode()))
	if err != nil {
		return qqQRCResult{}, errQQNotReached
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("Referer", "https://y.qq.com/")
	req.Header.Set("User-Agent", qqUA)
	resp, err := doHTTPTracked(lyricHTTPClient(qqHTTPTimeout), req)
	if err != nil {
		return qqQRCResult{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return qqQRCResult{}, errQQNotReached
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, qqResponseMaxBytes))
	if err != nil {
		return qqQRCResult{}, errQQNotReached
	}
	body := string(raw)
	m := qqLyricDownloadResultRe.FindStringSubmatch(body)
	if m == nil {
		return qqQRCResult{}, errQQNotReached
	}
	if m[1] != "0" && m[1] != "-1" {
		qqReportRejected(req.URL)
		return qqQRCResult{}, errQQNotReached
	}
	qqReportAccepted(req.URL)
	field := func(re *regexp.Regexp) string {
		if f := re.FindStringSubmatch(body); f != nil {
			return strings.TrimSpace(f[1])
		}
		return ""
	}
	res := qqQRCResult{tr: qqLyricDownloadTrack(field(qqLyricDownloadTransRe)), roma: qqLyricDownloadTrack(field(qqLyricDownloadRomaRe))}
	content := field(qqLyricDownloadContentRe)
	if dec := decryptQRC(content); dec != "" {
		return qqApplyDecrypted(res, dec), nil
	}
	// 解不开的是明文:没有逐字的歌原文段直接给不带时间戳的歌词。
	res.plain = untimedLyricsText(content)
	return res, nil
}

// qqLyricDownloadTrack 把译文 / 罗马音段变成逐行 LRC:先按密文解(罗马音段是加密的),解不开再按明文洗(译文段是明文)。
func qqLyricDownloadTrack(s string) string {
	if lrc := qqAuxiliaryLRC(s); lrc != "" {
		return lrc
	}
	return qqAuxiliaryPlainToLRC(s)
}
