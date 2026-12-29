package main

import (
	"context"
	"log"
	"maps"
	"slices"
	"strings"
)

// 播放器自带的封面当这首的封面(cover_source=player)。见 03 章决策 33。
//
// playerCoverURLFor 读到的是当前播放器从它本机数据里给这首记下的那张专辑图,身份跟设备封面一样由播放器自己保证,
// 但往往比它交给系统的那份清晰(KKBOX 交给系统的恒为 150×150)。三处用它:
//   - 设备封面要顶掉现有封面时,先看它是不是跟设备封面同一张图、更清晰(playerCoverOverDevice);
//   - 网易云 / Apple / QQ / 同专辑邻居都没给出封面、或给的明确是另一张专辑的,设备封面也还没到时,直接用它
//     (applyDeviceOrPlayerCover;存量的由后台补封面换,coverSweepFillFromPlayerCovers);
//   - 存量的小设备封面换成它,本机播放器数据里按歌名记着的也算(upgradeSmallDeviceCover);
//   - 小设备封面碰上它,不比是不是同一张图,用它(smallDeviceCoverYieldsTo)。

// playerCoverDisplayURL:当这首的封面用哪一档。KKBOX 记下的是 600 档(给 App 外面用),要画到歌词窗口的大卡上换成 1000 档:
// 图床按路径里的 fit 档出图,超过原图是放大的;coverURLIntendedEdge 从「1000x1000」读得出尺寸。别家原样用。
func playerCoverDisplayURL(cover string) string {
	if strings.Contains(cover, "i.kfs.io/") {
		return kkboxCoverAtEdge(cover, "1000")
	}
	return cover
}

// kkboxCoverAtEdge:KKBOX 图床地址末尾的 `/fit/<宽>x<高>.jpg` 换成 edge 档;不是这个形状的原样返回。
func kkboxCoverAtEdge(cover, edge string) string {
	i := strings.LastIndex(cover, "/fit/")
	if i < 0 || !strings.HasSuffix(cover, ".jpg") || !strings.Contains(cover, "i.kfs.io/") {
		return cover
	}
	return cover[:i] + "/fit/" + edge + "x" + edge + ".jpg"
}

type playerCoverKey struct{}

// withPlayerCover:这一拍读到的、正在放的播放器给这首记下的封面,交给首次解析、设备封面、外围补全这几条后台任务。
func withPlayerCover(ctx context.Context, cover string) context.Context {
	if cover == "" {
		return ctx
	}
	return context.WithValue(ctx, playerCoverKey{}, cover)
}

// playerCoverFor:ctx 上挂着的播放器自带封面,已换成当封面用的那一档;没有为 ""。
func playerCoverFor(ctx context.Context) string {
	cover, _ := ctx.Value(playerCoverKey{}).(string)
	return playerCoverDisplayURL(cover)
}

// playerCoverOverDevice:设备封面要顶掉现有封面(current)时,播放器自带的那张跟设备封面是同一张图、而且更清晰,就返回它;
// 否则返回 "",照旧用设备封面。判据就是 deviceCoverOverridesCandidate 那张表:同一张图拿清晰的,不是同一张身份优先。
// 要读本地图、取远程图比对,调用方不能持着 enrichMu。
func playerCoverOverDevice(ctx context.Context, deviceCoverURL, current string) string {
	return playerCoverOverDeviceWith(playerCoverFor(ctx), deviceCoverURL, current,
		func(device, candidate string) bool { return deviceCoverOverridesCandidate(ctx, device, candidate) })
}

// smallDeviceCoverYieldsTo:小设备封面(deviceCoverSmall)碰上播放器担保是这首的自带封面(playerCover 不空:这一拍在放的
// 播放器给的,或条目上记着的 player_covers)时,不比是不是同一张图,用自带的那张。小设备封面是网易云、洛雪这类客户端换歌
// 那一拍交给系统的低清图,那一拍常还挂着上一首的或占位图;自带封面是播放器按这首从本机数据里取的。按歌名记着的本机数据
// (localPlayerCovers)、歌词判决里的候选不担保是这首,不走这条。见 03 章决策 50。读本机文件,调用方不能持着 enrichMu。
func smallDeviceCoverYieldsTo(deviceCoverURL, playerCover string) bool {
	return playerCover != "" && deviceCoverSmall(deviceCoverURL)
}

// entryPlayerCover:条目上记着的播放器自带封面(player_covers),放过它的播放器(players)按顺序优先,其余按 bundle id 排;
// 没有为 ""。调用方持有 enrichMu。
func entryPlayerCover(e enrichEntry) string {
	for _, b := range e.Players {
		if c := e.PlayerCovers[b]; c != "" {
			return playerCoverDisplayURL(c)
		}
	}
	bundles := make([]string, 0, len(e.PlayerCovers))
	for b := range e.PlayerCovers {
		bundles = append(bundles, b)
	}
	slices.Sort(bundles)
	for _, b := range bundles {
		if c := e.PlayerCovers[b]; c != "" {
			return playerCoverDisplayURL(c)
		}
	}
	return ""
}

// playerCoverOverDeviceWith 是 playerCoverOverDevice 的判定,比对由调用方给(单测不取图)。
func playerCoverOverDeviceWith(cover, deviceCoverURL, current string, overrides func(device, candidate string) bool) string {
	if cover == "" || cover == current || overrides(deviceCoverURL, cover) {
		return ""
	}
	return cover
}

// applyDeviceOrPlayerCover 是 finishTrackEnrichment 收尾的封面取舍:上面按文字匹配挑出来的结果(e.CoverURL)、设备封面、
// 播放器自带的封面。要取图比对,调用方不能持着 enrichMu。
//
// 设备直送的封面身份由"读取时刻本身"保证,顶掉按文字匹配择优选出来的结果——不是"再比一次谁的分更高",是这件事本身
// 不需要再猜了。CoverAlbum 写本地这份 album(不是任何源自己报的专辑名):这份封面从一开始就是照着**这次播放**给的,天然对版。
// 这一顶**不是无条件的**:浏览器 MediaSession 给的封面常常只有 120×120(App 交设备封面的边长下限故意压到 64 就是为了
// 不漏掉它们,见 CoverArtReplacementGate.deviceArtworkMinEdge),歌词窗口那张大卡要画到 ~560px。判据不是"谁更大"
// (那会把"设备那张 120px 是**对的**、远端那张高清是**挂错的**"这种情形反过来),而是"两张图是不是同一张"——同一张就拿
// 高清那份,不一样就身份优先。完整判据表见 coverquality.go 头注。
//
// 后台补封面给专辑定下的封面(coverSettled)两样都不顶:定的时候已经跟设备封面按图比过。
func applyDeviceOrPlayerCover(ctx context.Context, e *enrichEntry, deviceCoverURL, album string) {
	if coverSettled(*e) {
		return
	}
	if deviceCoverURL == "" {
		// 那一串没给、或给的明确是另一张专辑的(coverOfAnotherAlbum):用播放器自带的,见 03 章决策 51。
		if e.CoverURL == "" || coverOfAnotherAlbum(*e, album) {
			if cover := playerCoverFor(ctx); cover != "" {
				e.CoverURL, e.CoverSource, e.CoverAlbum = cover, "player", album
			}
		}
		return
	}
	if pc := playerCoverFor(ctx); smallDeviceCoverYieldsTo(deviceCoverURL, pc) {
		e.CoverURL, e.CoverSource, e.CoverAlbum = pc, "player", album
		return
	}
	if !deviceCoverOverridesCandidate(ctx, deviceCoverURL, e.CoverURL) {
		return
	}
	if cover := playerCoverOverDevice(ctx, deviceCoverURL, e.CoverURL); cover != "" {
		e.CoverURL, e.CoverSource, e.CoverAlbum = cover, "player", album
		return
	}
	// 顶掉的候选跟设备封面是同一张图时留下它的地址,给 App 外面用(见 devicePublicCover)。
	if public := devicePublicCover(ctx, deviceCoverURL, e.CoverURL); public != "" {
		e.PublicCoverURL, e.PublicCoverFor = public, deviceCoverURL
	}
	e.CoverURL, e.CoverSource, e.CoverAlbum = deviceCoverURL, "device", album
}

// deviceCoverUpgradeTried:这次启动里哪些条目已经试过把小设备封面换成播放器自带的那张(trackEnrichment 换歌那一拍判)。
// 调用方持有 enrichMu。
var deviceCoverUpgradeTried = map[string]bool{}

// localPlayerCovers:本机播放器数据里按歌名记着的这首的封面 —— KKBOX 客户端缓存的单曲详情、网易云客户端曲库(专辑对得上的,
// 网易云在放这首时是播放队列里这一版的,见 neteaseLocalCoverURL),不看现在哪个播放器在放;都没有返回空。只用来给小设备封面找同一张图的清晰版(upgradeSmallDeviceCover 比过是同一张图
// 才换)。要读别的 App 的本机文件,调用方不能持着 enrichMu。包级变量:单测换成桩(TestMain 里默认没有)。
var localPlayerCovers = func(artist, title, album string, durationSecs float64) []string {
	var out []string
	if c := kkboxPlayingInfoFor(artist, title, durationSecs).cover; c != "" {
		out = append(out, c)
	}
	if c := neteaseLocalCoverURL(artist, title, album, durationSecs); c != "" {
		out = append(out, c)
	}
	return out
}

// coverCandidate:一张拿来跟小设备封面比的封面,和换上之后记成的来源。vouched:它是这首歌的封面由播放器担保(播放器自己给的、
// 本机播放器数据里按歌名记着的),歌词判决里各源候选自带的不算,见 deviceCoverDecision 的同名参数。
type coverCandidate struct {
	url, source string
	vouched     bool
}

// decisionCoverCandidatesMax:各源候选自带的封面最多比这么多张(每张要取一次缩图)。
const decisionCoverCandidatesMax = 6

// candidateCoverURLOK:候选自带的封面地址能不能用 —— 只认 https(这张要存进缓存、给 App 外面用)。包级变量:单测换成认本机文件。
var candidateCoverURLOK = func(u string) bool { return strings.HasPrefix(u, "https://") }

// decisionCandidateCovers:这首歌词判决里各源候选自带的封面(去重,最多 decisionCoverCandidatesMax 张),来源记各自的源名。
// 只拿来给小设备封面找同一张图的清晰版:身份由跟设备封面比对保证,不看这条候选是不是这首歌。判决的明细存在旁路文件里时
// 要读一次文件,调用方不能持着 enrichMu。见 03 章决策 36。
func decisionCandidateCovers(key string, d *lyricsDecision) []coverCandidate {
	d = withDecisionDetails(key, d)
	if d == nil {
		return nil
	}
	var out []coverCandidate
	for _, c := range d.Candidates {
		if !candidateCoverURLOK(c.CoverURL) || slices.ContainsFunc(out, func(x coverCandidate) bool { return x.url == c.CoverURL }) {
			continue
		}
		if out = append(out, coverCandidate{url: c.CoverURL, source: c.Source}); len(out) == decisionCoverCandidatesMax {
			break
		}
	}
	return out
}

// winnerCandidateCover:歌词判决里得了正分的候选自带的封面,只认 https,专辑要对得上(candidateCoverAlbumFits);返回封面、
// 源名、它报的专辑名。先看胜出的那个源(同源只看排在最前的那条),它没有能用的再按候选顺序看别的源。三源、同专辑邻居、
// 设备封面、播放器自带的都没给出封面时拿它兜底。见 03 章决策 36、38。
func winnerCandidateCover(d *lyricsDecision, album string) (cover, source, coverAlbum string) {
	return winnerCandidateCoverSkipping(d, album, nil)
}

// winnerCandidateCoverSkipping:同 winnerCandidateCover,skip 里的地址不要。
func winnerCandidateCoverSkipping(d *lyricsDecision, album string, skip map[string]bool) (cover, source, coverAlbum string) {
	if d == nil || d.Winner == "" {
		return "", "", ""
	}
	usable := func(c lyricsDecisionCandidate) bool {
		return c.Score > 0 && candidateCoverURLOK(c.CoverURL) && !skip[c.CoverURL] && candidateCoverAlbumFits(c.Album, album)
	}
	for _, c := range d.Candidates {
		if c.Source == d.Winner {
			if usable(c) {
				return c.CoverURL, c.Source, c.Album
			}
			break
		}
	}
	seen := map[string]bool{d.Winner: true}
	for _, c := range d.Candidates {
		if seen[c.Source] {
			continue
		}
		seen[c.Source] = true
		if usable(c) {
			return c.CoverURL, c.Source, c.Album
		}
	}
	return "", "", ""
}

// coverOfAnotherAlbum:条目这张封面自己报的专辑明确不是本地这张(candidateCoverAlbumFits 判不过)—— 按文字匹配挑出来的
// 网易云 / Apple 那张落在了合辑、精选集或别的发行上。本地没报专辑、这张封面没报专辑(早先存下的 QQ 封面)时判不出来,返回 false。
// 设备封面、播放器自带的记的就是本地专辑,恒为 false;后台补封面给专辑定下的(coverSettled)按图比过,也是 false。纯函数。
// 见 03 章决策 44、48。
func coverOfAnotherAlbum(e enrichEntry, album string) bool {
	if e.CoverURL == "" || coverSettled(e) || strings.TrimSpace(album) == "" || strings.TrimSpace(e.CoverAlbum) == "" {
		return false
	}
	return !candidateCoverAlbumFits(e.CoverAlbum, album)
}

// candidateCoverAlbumFits:候选报的专辑能不能当本地这首的专辑:本地没报专辑(占位专辑名也算没报,见 albumIsPlaceholder);
// 逐字对上(albumScore 200);一个包含另一个(100)且两边的版本限定词一样(「半生雪」对「半生雪 (DJ版)」不算)。纯函数。
func candidateCoverAlbumFits(candidateAlbum, album string) bool {
	if strings.TrimSpace(coverAlbumOrNone(album)) == "" {
		return true
	}
	switch albumScore(candidateAlbum, album) {
	case 200:
		return true
	case 100:
		return maps.Equal(titleVersionTags(candidateAlbum), titleVersionTags(album))
	}
	return false
}

// upgradeSmallDeviceCover:存量的小设备封面(deviceCoverURL)换成同一张图的清晰版 —— 依次试 ctx 上这一拍在放的播放器给的、
// 本机播放器数据里按歌名记着的(localPlayerCovers)、这首歌词判决里各源候选自带的(decisionCandidateCovers),头一张跟设备
// 封面是同一张图、更清晰的就用,判据同 playerCoverOverDevice;歌词判决里的候选不担保是这首歌,补边设备图那一档也只认同一张图
// (deviceCoverDecision 的 vouched)。前两种记成 player,候选的记成那个源。都不是同一张图时,这一拍在放的播放器给的、没有就
// 条目上记着的 player_covers,按 smallDeviceCoverYieldsTo 换上。返回换没换。
// trackEnrichment 换歌那一拍和后台补封面(coversweep.go)用;调用方先占上 enrichInflight,这里收工时放掉。
func upgradeSmallDeviceCover(ctx context.Context, key, deviceCoverURL, artist, title, album string,
	durationSecs float64) bool {
	defer func() {
		enrichMu.Lock()
		delete(enrichInflight, key)
		enrichMu.Unlock()
	}()
	var candidates []coverCandidate
	add := func(c coverCandidate) {
		if c.url != "" && !slices.ContainsFunc(candidates, func(x coverCandidate) bool { return x.url == c.url }) {
			candidates = append(candidates, c)
		}
	}
	add(coverCandidate{url: playerCoverFor(ctx), source: "player", vouched: true})
	for _, c := range localPlayerCovers(artist, title, album, durationSecs) {
		add(coverCandidate{url: playerCoverDisplayURL(c), source: "player", vouched: true})
	}
	enrichMu.Lock()
	decision := enrichCache.at(key).LyricsDecision
	enrichMu.Unlock()
	for _, c := range decisionCandidateCovers(key, decision) {
		add(c)
	}
	var chosen coverCandidate
	for _, c := range candidates {
		if playerCoverOverDeviceWith(c.url, deviceCoverURL, "", func(device, candidate string) bool {
			return deviceCoverOverrides(ctx, device, candidate, c.vouched)
		}) != "" {
			chosen = c
			break
		}
	}
	samePicture := chosen.url != ""
	if !samePicture {
		enrichMu.Lock()
		cur := enrichCache.at(key)
		enrichMu.Unlock()
		own := playerCoverFor(ctx)
		if own == "" {
			own = entryPlayerCover(cur)
		}
		// 后台补封面给专辑定下的(coverSettled)按图比过,不换。
		if !coverSettled(cur) && smallDeviceCoverYieldsTo(deviceCoverURL, own) {
			chosen = coverCandidate{url: own, source: "player", vouched: true}
		}
	}
	if chosen.url == "" {
		return false
	}
	cover := chosen.url
	accent := ""
	if webRelayConfigured() {
		accent = dominantColor(ctx, cover)
	}
	enrichMu.Lock()
	e, ok := enrichCache.get(key)
	// 这段时间里条目被删了、还在首次解析,或者封面已经换过了:不写。
	if !ok || enrichProvisional[key] || e.CoverSource != "device" || e.CoverURL != deviceCoverURL {
		enrichMu.Unlock()
		return false
	}
	e.CoverURL, e.CoverSource, e.CoverAlbum, e.AccentColor = cover, chosen.source, album, accent
	enrichCache.set(key, e)
	enrichDirty = true
	enrichMu.Unlock()
	if cur := enrichPlayingKey.Load(); !coverSweepSaveDeferred(ctx) || (cur != nil && *cur == key) {
		// 后台补封面那一遍攒着存(见 coversweep.go);正在播的这首照常当场存。
		requestEnrichSaveFor(key)
	}
	if samePicture {
		log.Printf("cover: %q device artwork gives way to the same picture from %s: %s", key, chosen.source, cover)
	} else {
		log.Printf("cover: %q small device artwork gives way to the player's own cover: %s", key, cover)
	}
	if enrichNotify != nil {
		select {
		case enrichNotify <- struct{}{}:
		default:
		}
	}
	return true
}
