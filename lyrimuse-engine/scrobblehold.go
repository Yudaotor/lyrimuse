package main

import (
	"encoding/json"
	"log"
	"os"
	"slices"
	"strings"
	"time"
)

// 测试播放不记收听:命中下面任一条的会话不发 ListenBrainz 的 playing_now / single、不发 Last.fm 的 updateNowPlaying /
// scrobble,也不写本地收听日志和两份待重发队列;网页中继也不把它当「Mac 正在放」推(pushRelayState)。见 12 章决策 98、99。
//
//   - 测试期开关(scrobbleHoldPath):App 的 `lyrimuse://debug/scrobble-hold` 写的租约表,任一租约没到期就算开着。
//     每条租约最长 scrobbleHoldMax,从写入时刻(since)算起,until 写得再远也按这个封顶:忘了关最多吞掉这么久的真实收听。
//   - 测试曲名单(testtracks_generated.go,生成自 shared/test-tracks.json,App 的 Discord「正在听」读同一份):
//     合成测试曲按歌手认;没写歌手标签的现成素材按歌名整串认(歌手为空才看,13 章决策 17)。开关没开也不记。
//   - 停在播放器里的测试曲(parkedTestTracks):开关开着时放过的那一首,开关收掉之后那个播放器只要还停在这首,
//     App、引擎、播放器重启之后照旧挡;那个播放器换成别的歌、或 App 送来放掉请求才放掉。见 12 章决策 164、175。
//
// 判定挂在会话上、只往上棘轮(playSession.scrobbleHold,跟 isAd 同一个形状):开关中途到期或被关掉,已经认成测试的那一首
// 照旧不记;开关中途才打开,下一个出口(正在播放、到点提交、退出兜底、中继推送)就认上。因为开关认上的只在这一拍会话
// 正在放时棘轮、记成停着的测试曲;停着的只挡这一拍,开关打开前就停着、开关期间一直没放的歌收掉开关之后照常记。歌词的首次解析照常;
// 已有条目的后台任务分派(trackEnrichment 那条链)少了正在播放、到点提交、中继推送带来的那几次调用,测试播放里
// 只在开播那一次和取设备封面让出的那一次过(见 09 章决策 486)。

// scrobbleHoldMax:带了 bundle(只挡那个播放器)的租约最长多久,推送暂停的租约也用它。App 侧的上限
// (`LyrimuseDeepLink.maxScrobbleHoldMinutes`)跟它相同,两处一起改。
const scrobbleHoldMax = 2 * time.Hour

// scrobbleHoldGlobalMax:没写 bundle(挡所有播放器)的测试期租约最长多久。挡所有播放器会连用户自己在听的真歌一起吞掉,
// 封得比带 bundle 的短;忘了关最多吞掉这么久。App 侧的上限(`LyrimuseDeepLink.maxGlobalScrobbleHoldMinutes`)跟它相同,两处一起改。
// 测试期开关开着时放过、已经记成停着的测试曲不随这个上限放掉(parkedTestTracks),这个上限只收窄还能认上新歌的那段窗口。
const scrobbleHoldGlobalMax = 10 * time.Minute

// scrobbleHoldPath 由 main() 设定;为空(单测、一次性子命令)时开关一律当关着。
var scrobbleHoldPath string

type scrobbleHoldLease struct {
	ID    string `json:"id"`
	Since int64  `json:"since"`
	Until int64  `json:"until"`
	// Bundle 为空挡所有播放器(封顶 scrobbleHoldGlobalMax),写了就只挡这个播放器(封顶 scrobbleHoldMax);推送暂停的租约不写。
	Bundle string `json:"bundle,omitempty"`
}

type scrobbleHoldFile struct {
	Holds []scrobbleHoldLease `json:"holds"`
}

// holdLeaseQuery:holdLeasesUntil 的口径。只认挡所有播放器(Bundle 为空)或正好挡这个播放器(matchBundle)的租约;
// matchBundle 为空(播放器认不出来)时只剩挡所有的那条,跟 App ScrobbleHold.activeUntil 口径一致。acceptAllBundles
// (推送暂停)时所有租约一律都认、不按 matchBundle 收窄。Bundle 为空的租约封顶 globalMax,写了 Bundle 的封顶 scopedMax。
type holdLeaseQuery struct {
	matchBundle      string
	acceptAllBundles bool
	globalMax        time.Duration
	scopedMax        time.Duration
}

// heldBundleMatches:写着 wanted 的租约(或放掉请求)管不管 bundle 这个播放器。比法同 bundleInExclusion:wanted 是它自己、
// 它的本体、它的宿主都算,所以写 com.apple.Safari 管得到报会话的 com.apple.WebKit.GPU,写浏览器管得到它的网页应用。
// 反过来只有媒体进程当宿主看;写一个网页应用的只管它自己,别放宽成「宿主相同就算」,那会连同一个浏览器里别的页面一起挡。
// Swift 侧 ScrobbleHold.heldBundleMatches 同一套。
func heldBundleMatches(wanted, bundle string) bool {
	if wanted == "" || bundle == "" {
		return false
	}
	if owner, ok := mediaProxyOwners[wanted]; ok {
		wanted = owner
	}
	wanted = canonicalPlayerBundleID(wanted)
	return wanted == canonicalPlayerBundleID(bundle) || wanted == playerHostBundleID(bundle)
}

// sameHeldPlayer:a、b 是同一个播放器的两种报法(Safari 与它的媒体进程、浏览器与它的网页应用、同一家的几个版本)。
func sameHeldPlayer(a, b string) bool {
	return a == b || heldBundleMatches(a, b) || heldBundleMatches(b, a)
}

// scrobbleHoldUntil:bundle 这个播放器此刻被测试期开关挡到什么时候;没挡返回零值。文件不在、读不了、解析不了都当关着
// (这道闸只拦测试,坏文件不该吞掉真实收听)。
func scrobbleHoldUntil(bundle string, now time.Time) time.Time {
	return holdLeasesUntil(scrobbleHoldPath, "scrobble hold", now,
		holdLeaseQuery{matchBundle: bundle, globalMax: scrobbleHoldGlobalMax, scopedMax: scrobbleHoldMax})
}

// holdLeasesUntil:path 那份租约表(scrobbleHoldFile 的格式)此刻开着的租约里最晚的到期时刻。path 为空、文件不在、
// 读不了、解析不了都当关着。测试期开关和推送暂停(pushhold.go)共用,口径由 q 给。
func holdLeasesUntil(path, label string, now time.Time, q holdLeaseQuery) time.Time {
	if path == "" {
		return time.Time{}
	}
	data, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return time.Time{}
	}
	var f scrobbleHoldFile
	if err := json.Unmarshal(data, &f); err != nil {
		warnf("%s: cannot parse %s, treating as off: %v", label, path, err)
		return time.Time{}
	}
	var latest time.Time
	for _, h := range f.Holds {
		since := time.Unix(h.Since, 0)
		// 没写 since、或 since 在将来的租约封顶算不出来,不认。
		if h.Since <= 0 || since.After(now.Add(time.Minute)) {
			continue
		}
		// 查某个播放器时,只认挡所有播放器的和正好挡它的(本体 / 别名 / 网页宿主对齐);matchBundle 为空(认不出播放器)时
		// 只剩挡所有的那条。acceptAllBundles(推送暂停)不按播放器收窄,所有租约都认。
		if !q.acceptAllBundles && h.Bundle != "" && !heldBundleMatches(h.Bundle, q.matchBundle) {
			continue
		}
		maxSpan := q.scopedMax
		if h.Bundle == "" {
			maxSpan = q.globalMax
		}
		until := time.Unix(h.Until, 0)
		if limit := since.Add(maxSpan); until.After(limit) {
			until = limit
		}
		if now.Before(until) && until.After(latest) {
			latest = until
		}
	}
	return latest
}

type testTrackMarks struct {
	ArtistPrefixes []string
	Artists        []string
	UntaggedTitles []string
}

var testTracks = testTrackMarks{ArtistPrefixes: normalizeTestArtists(testTrackArtistPrefixes),
	Artists: normalizeTestArtists(testTrackArtists), UntaggedTitles: normalizeTestArtists(testTrackUntaggedTitles)}

// normalizeTestArtists:名单按比对口径(去首尾空白、小写)存一份。App 侧 ScrobbleHold.isTestTrack 同一口径。
func normalizeTestArtists(list []string) []string {
	out := make([]string, 0, len(list))
	for _, s := range list {
		out = append(out, strings.ToLower(strings.TrimSpace(s)))
	}
	return out
}

// isTestTrack:歌手是合成测试曲专用的写法,或者歌手为空、歌名是名单里没写歌手标签的测试素材。整串比对或前缀比对,
// 不做子串匹配:名单要窄,真实歌手、真歌不能被带进来。
func isTestTrack(artist, title string) bool {
	a := strings.ToLower(strings.TrimSpace(artist))
	if a == "" {
		t := strings.ToLower(strings.TrimSpace(title))
		return t != "" && slices.Contains(testTracks.UntaggedTitles, t)
	}
	for _, p := range testTracks.ArtistPrefixes {
		if p != "" && strings.HasPrefix(a, p) {
			return true
		}
	}
	for _, x := range testTracks.Artists {
		if a == x {
			return true
		}
	}
	return false
}

// testTrackHoldReason:命中测试曲名单时的挡因。名单本身不随开关走,不用记成停着的测试曲。
const testTrackHoldReason = "test track"

// parkedTestTrackHoldReason:开关已经收掉、播放器还停在开关开着时认上的那一首。
const parkedTestTrackHoldReason = "parked test track"

// testModeHoldReasonPrefix:测试期开关挡住时的挡因前缀。放掉请求(takeUnparkRequest)靠它跟测试曲名单的挡因分开:
// 开关挡的能放掉,名单挡的不放。
const testModeHoldReasonPrefix = "test mode until "

// scrobbleHoldReason:bundle 这个播放器的这一首此刻该不该挡、因为什么;空串 = 照常记。名单优先,命中名单的不用看开关。
func scrobbleHoldReason(bundle, artist, title string, now time.Time) string {
	if isTestTrack(artist, title) {
		return testTrackHoldReason
	}
	if until := scrobbleHoldUntil(bundle, now); !until.IsZero() {
		return testModeHoldReasonPrefix + until.UTC().Format(time.RFC3339)
	}
	return ""
}

// testHoldReason:scrobbleHoldReason 之外再看播放器 bundle 是不是还停在开关期间认上的那一首。
func (p *poller) testHoldReason(bundle, artist, title string, now time.Time) string {
	if reason := scrobbleHoldReason(bundle, artist, title, now); reason != "" {
		return reason
	}
	if p.parked.holds(bundle, artist, title) {
		return parkedTestTrackHoldReason
	}
	return ""
}

// holdPlayer:会话此刻算在哪个播放器头上。会话 key 不含 bundle,同一首歌换播放器接着放还是同一个会话(两边挡不挡一致时),
// handle 每拍按 p.cur 更新(见 holdFollowsPlayer);没换过就是开会话时那个。
func (s *playSession) holdPlayer() string {
	if s.player != "" {
		return s.player
	}
	return s.meta.Bundle
}

// holdChangesWithPlayer:会话 s 的这首歌此刻由 p.cur 的播放器在放,而且换了播放器之后挡不挡跟 s 不一样。这样的两段不能算成
// 一次收听:挡着的那段时长不能记到真收听头上,真收听那段也不能跟着测试播放一起丢。
// 见 12 章决策 229。
func (p *poller) holdChangesWithPlayer(s *playSession, now time.Time) bool {
	from, to := s.holdPlayer(), p.cur.Bundle
	if to == "" || sameHeldPlayer(from, to) {
		return false
	}
	return (s.scrobbleHold != "") != (p.testHoldReason(to, p.cur.Artist, p.cur.Title, now) != "")
}

// holdFollowsPlayer:同一首歌续在同一个会话里的那几拍调:播放器换了就记下新的,在放的当场判一次挡不挡。
// 不能等提交、中继推送那几个出口再判:没配中继、又没到门槛时一个出口都不过,开关收掉之后就认不出这段是测试播放。
func (p *poller) holdFollowsPlayer(now time.Time) {
	s := p.sess
	if to := p.cur.Bundle; to != "" && to != s.holdPlayer() {
		p.parked.moveOn(to, p.cur.Artist, p.cur.Title)
		s.player = to
		if s.scrobbleHold != "" && s.scrobbleHold != testTrackHoldReason && p.cur.Playing {
			p.parked.park(to, p.cur.Artist, p.cur.Title, now)
		}
	}
	if p.cur.Playing && !p.curStale {
		p.heldForTest(s, p.cur.Artist, p.cur.Title, now)
	}
}

// heldForTest:会话 s(这一拍的歌手是 artist)要不要挡。第一次判成要挡时记进会话并打一行日志,之后一直挡。
// 不是因为名单挡的,记成这个播放器停着的测试曲(开关收掉之后、重启之后照旧认)。因为开关挡、这一拍会话没在放的
// 只挡这一拍,不记进会话、不记成停着的测试曲。
func (p *poller) heldForTest(s *playSession, artist, title string, now time.Time) bool {
	if s.scrobbleHold != "" {
		return true
	}
	reason := p.testHoldReason(s.holdPlayer(), artist, title, now)
	if reason == "" {
		return false
	}
	if reason != testTrackHoldReason && reason != parkedTestTrackHoldReason && !p.sessionPlaying(s) {
		return true
	}
	s.scrobbleHold = reason
	if reason != testTrackHoldReason {
		p.parked.park(s.holdPlayer(), artist, title, now)
	}
	log.Printf("scrobble hold (%s): %s - %s, no now playing, listens, local listen log or relay card", reason, artist, title)
	return true
}

// sessionPlaying:会话 s 就是此刻的曲目,而且这一拍在放。
func (p *poller) sessionPlaying(s *playSession) bool {
	return s == p.sess && p.cur.Playing && p.cur.key() == s.key
}

// heldReasonLabel:日志里写的挡因;只挡这一拍(没记进会话)的写成 test mode。
func heldReasonLabel(s *playSession) string {
	if s.scrobbleHold == "" {
		return "test mode"
	}
	return s.scrobbleHold
}

// curHeldForTest:此刻的曲目(p.cur)是不是测试播放。会话就是这一首时按会话判(认上之后不回落,跟打卡同一个结论);
// 会话还没跟上这一首时直接看名单、开关和停着的测试曲,不记账。
func (p *poller) curHeldForTest(now time.Time) bool {
	if p.sess != nil && p.sess.key == p.cur.key() {
		return p.heldForTest(p.sess, p.cur.Artist, p.cur.Title, now)
	}
	return p.testHoldReason(p.cur.Bundle, p.cur.Artist, p.cur.Title, now) != ""
}

// scrobbleHoldParkedPath 由 main() 设定;为空(单测、一次性子命令)时停着的测试曲只记在内存里。
var scrobbleHoldParkedPath string

// parkedTestTracksMax:最多记几个播放器,多了丢记得最早的。
const parkedTestTracksMax = 32

type parkedTestTrack struct {
	Bundle string `json:"bundle"`
	Artist string `json:"artist"`
	Title  string `json:"title"`
	At     int64  `json:"at"`
}

type parkedTestTracksFile struct {
	Tracks []parkedTestTrack `json:"tracks"`
}

// parkedTestTracks:每个播放器(bundle)停着的测试曲,一个播放器只记一首,按歌手 + 歌名认(去首尾空白、不分大小写,
// 不看专辑:专辑晚到、播放器重启后补上都还是这一首)。开关开着时认上一首就记下(heldForTest);那个播放器报出别的歌时
// 放掉(moveOn)。只在主循环上读写;第一次用到时从 scrobbleHoldParkedPath 读,改了就整份写回。
type parkedTestTracks struct {
	loaded   bool
	byBundle map[string]parkedTestTrack
}

func parkedTrackIdentity(artist, title string) string {
	return strings.ToLower(strings.TrimSpace(artist)) + "\x1f" + strings.ToLower(strings.TrimSpace(title))
}

func (pk *parkedTestTracks) load() {
	if pk.loaded {
		return
	}
	pk.loaded = true
	pk.byBundle = map[string]parkedTestTrack{}
	if scrobbleHoldParkedPath == "" {
		return
	}
	data, err := os.ReadFile(scrobbleHoldParkedPath)
	if err != nil {
		noteFileErr("read", scrobbleHoldParkedPath, err)
		return
	}
	var f parkedTestTracksFile
	if err := json.Unmarshal(data, &f); err != nil {
		warnf("scrobble hold: cannot parse %s, no parked test tracks: %v", scrobbleHoldParkedPath, err)
		return
	}
	for _, t := range f.Tracks {
		pk.byBundle[t.Bundle] = t
	}
}

func (pk *parkedTestTracks) save() {
	if scrobbleHoldParkedPath == "" {
		return
	}
	f := parkedTestTracksFile{Tracks: make([]parkedTestTrack, 0, len(pk.byBundle))}
	for _, t := range pk.byBundle {
		f.Tracks = append(f.Tracks, t)
	}
	slices.SortFunc(f.Tracks, func(a, b parkedTestTrack) int { return strings.Compare(a.Bundle, b.Bundle) })
	data, err := json.Marshal(f)
	if err != nil {
		return
	}
	if err := writeFileAtomic(scrobbleHoldParkedPath, data); err != nil {
		warnf("scrobble hold: saving parked test tracks failed (%v), a restart forgets them", err)
	}
}

// holds:bundle 那个播放器停着的测试曲是不是这一首。
func (pk *parkedTestTracks) holds(bundle, artist, title string) bool {
	pk.load()
	t, ok := pk.byBundle[bundle]
	return ok && parkedTrackIdentity(t.Artist, t.Title) == parkedTrackIdentity(artist, title)
}

// park:记下 bundle 那个播放器停在这一首测试播放上,换掉它之前记的那首。
func (pk *parkedTestTracks) park(bundle, artist, title string, now time.Time) {
	if pk.holds(bundle, artist, title) {
		return
	}
	if len(pk.byBundle) >= parkedTestTracksMax {
		oldest := ""
		for b, t := range pk.byBundle {
			if oldest == "" || t.At < pk.byBundle[oldest].At {
				oldest = b
			}
		}
		delete(pk.byBundle, oldest)
	}
	pk.byBundle[bundle] = parkedTestTrack{Bundle: bundle, Artist: artist, Title: title, At: now.Unix()}
	pk.save()
}

// moveOn:bundle 那个播放器报出了这一首;跟它停着的测试曲不是同一首就放掉。歌手歌名都空的读数不算换歌。
func (pk *parkedTestTracks) moveOn(bundle, artist, title string) {
	pk.load()
	t, ok := pk.byBundle[bundle]
	if !ok || strings.TrimSpace(artist) == "" && strings.TrimSpace(title) == "" ||
		parkedTrackIdentity(t.Artist, t.Title) == parkedTrackIdentity(artist, title) {
		return
	}
	delete(pk.byBundle, bundle)
	pk.save()
	log.Printf("scrobble hold: %s moved on from the parked test track %s - %s", bundle, t.Artist, t.Title)
}

// drop:放掉 wanted 管得到的播放器(heldBundleMatches)停着的测试曲;一首都没有返回 false。
func (pk *parkedTestTracks) drop(wanted string) bool {
	pk.load()
	dropped := false
	for bundle, t := range pk.byBundle {
		if !heldBundleMatches(wanted, bundle) {
			continue
		}
		delete(pk.byBundle, bundle)
		dropped = true
		log.Printf("scrobble hold: dropped the parked test track of %s on request: %s - %s", bundle, t.Artist, t.Title)
	}
	if dropped {
		pk.save()
	}
	return dropped
}

// scrobbleHoldUnparkPath 由 main() 设定:App 的 `debug/scrobble-hold-parked?drop=<bundle>` 写 {"bundles":[…]},
// 主循环每拍看一次(takeUnparkRequest),读走就删。为空时不看。
var scrobbleHoldUnparkPath string

type unparkRequest struct {
	Bundles []string `json:"bundles"`
}

// takeUnparkRequest:有放掉请求就放掉那几个播放器停着的测试曲;此刻的会话正因为其中一首挡着的,一起放掉。
func (p *poller) takeUnparkRequest() {
	if scrobbleHoldUnparkPath == "" {
		return
	}
	data, err := claimRequestFile(scrobbleHoldUnparkPath)
	if err != nil {
		return
	}
	var req unparkRequest
	if err := json.Unmarshal(data, &req); err != nil {
		warnf("scrobble hold: cannot parse the unpark request: %v", err)
		return
	}
	for _, bundle := range req.Bundles {
		p.parked.drop(bundle)
		// 此刻的会话正因为这个播放器挡着的,一起放掉:开关挡的(test mode until …)和已经记成停着的都放,
		// 名单挡的(test track)不放 —— 名单不随放掉请求走。
		if p.sess != nil && heldBundleMatches(bundle, p.sess.holdPlayer()) && droppableHoldReason(p.sess.scrobbleHold) {
			p.sess.scrobbleHold = ""
		}
	}
}

// droppableHoldReason:放掉请求能不能放掉这个挡因。测试期开关挡的、已经记成停着的能放,测试曲名单挡的不放。
func droppableHoldReason(reason string) bool {
	return reason == parkedTestTrackHoldReason || strings.HasPrefix(reason, testModeHoldReasonPrefix)
}
