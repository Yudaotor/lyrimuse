package main

import (
	"bytes"
	"context"
	"log"
	"log/slog"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode/utf16"
)

// 放本地文件的播放器正在放的那首,同目录同名的 .lrc —— 用户自己给这个文件配的歌词。App 找到正在放的文件
// (reAMP 和放本机文件的 QQ 音乐、网易云、酷狗、Spotify 按进程号找开着的文件,VOX 由脚本接口直接给,Pine 读界面,Apple Music 换歌时
// 问一次脚本的 location,any-listen 按它的库认出队列里这一条),把路径写进播放状态(local_file);洛雪由引擎读它的库,any-listen 的
// App 没报时引擎同样读它的库兜底(poller.go 每拍记当前文件那里)。
// 只在正用它放这首时读。
//
// 不是歌词源:不进源清单,同 KKBOX 本地歌词(16 章 4.3)。players.json 里 reAMP、VOX、Pine 的 nativeLyricSource 填它
// (`playsLocalFiles` 按它认);Apple Music 自家源是 applemusic,另外记在 `playsLocalFiles` 和同源加权的目标里
// (setNativeLyricSourcesForPlayer)。按文件认这首、不靠搜,置 identityFromLocalClient 享受同源加权。见 02 章决策 126、178。

// localFileLyricsSource:同名 .lrc 那份候选的来源名(歌词缓存的 lyrics_source、决策记录、界面上的来源都用它)。
const localFileLyricsSource = "localfile"

// localFileLyricsMaxBytes:大过这个的 .lrc 不读(不是歌词)。
const localFileLyricsMaxBytes = 1 << 20

var (
	localFileCurrentMu sync.Mutex
	// localFileCurrent:App 此刻报的当前曲目、播放器和它的文件(只对放本地文件的播放器记)。
	localFileCurrent struct{ bundle, artist, title, path string }
)

// playsLocalFiles:这个播放器会放用户自己的文件:players.json 里 nativeLyricSource 填 localfile 的(reAMP、VOX、Pine),
// 加上 playsLocalFilesBesidesStreaming 那几家。
func playsLocalFiles(bundleID string) bool {
	player := playerForBundleID(bundleID)
	return player != "" && (playerNativeLyricSources[player] == localFileLyricsSource || playsLocalFilesBesidesStreaming(player))
}

// playsLocalFilesBesidesStreaming:自家另有歌词源、也放用户自己文件的播放器:放资料库里本地文件的 Apple Music、放本地列表的
// 洛雪(文件路径由引擎从洛雪的列表读,lxMusicLocalFilePath)、放本机文件的 any-listen(引擎从它的播放队列读,anyListenLocalFilePath)、
// 用「打开文件」放本机文件的 QQ 音乐、网易云、酷狗和从「本地文件」列表放的 Spotify(App 按进程号找开着的文件,PlayerOpenFile)。
// 放本地文件时文件旁的 .lrc、文件标签里的歌词就是它自己的那份,同源加权也算 localfile。
func playsLocalFilesBesidesStreaming(player string) bool {
	switch player {
	case playerAppleMusic, playerLXMusic, playerAnyListen, playerQQMusic, playerNetease, playerKugou, playerSpotify:
		return true
	}
	return false
}

// noteLocalFileCurrentTrack:每拍读到 App 的播放状态时记下当前曲目的文件。不是放本地文件的播放器或没有文件时清掉。
func noteLocalFileCurrentTrack(bundleID, artist, title, path string) {
	if !playsLocalFiles(bundleID) || path == "" {
		bundleID, artist, title, path = "", "", "", ""
	}
	localFileCurrentMu.Lock()
	defer localFileCurrentMu.Unlock()
	localFileCurrent.bundle, localFileCurrent.artist, localFileCurrent.title, localFileCurrent.path = bundleID, artist, title, path
}

// localFileCurrentTrack:App 此刻报的当前曲目的播放器、歌手、歌名和文件;不是放本地文件为空。
func localFileCurrentTrack() (bundleID, artist, title, path string) {
	localFileCurrentMu.Lock()
	defer localFileCurrentMu.Unlock()
	c := localFileCurrent
	return c.bundle, c.artist, c.title, c.path
}

// localFileCurrentPath:App 此刻报的当前曲目就是这首(歌手、歌名不分大小写相同)时它的文件,否则 ""。
func localFileCurrentPath(artist, title string) string {
	localFileCurrentMu.Lock()
	cur := localFileCurrent
	localFileCurrentMu.Unlock()
	if cur.path == "" || !strings.EqualFold(strings.TrimSpace(cur.artist), strings.TrimSpace(artist)) ||
		!strings.EqualFold(strings.TrimSpace(cur.title), strings.TrimSpace(title)) {
		return ""
	}
	return cur.path
}

// localFileLyricsName:一个目录的文件名里,跟音频文件同名(不含扩展名,区分大小写)、扩展名是 .lrc(不分大小写)的那个;没有为 ""。
func localFileLyricsName(audioName string, entries []string) string {
	base := strings.TrimSuffix(audioName, filepath.Ext(audioName))
	for _, name := range entries {
		ext := filepath.Ext(name)
		if strings.EqualFold(ext, ".lrc") && strings.TrimSuffix(name, ext) == base {
			return name
		}
	}
	return ""
}

// localFileLRCTimestamp:LRC 的时间标签 [mm:ss] / [mm:ss.xx]。
var localFileLRCTimestamp = regexp.MustCompile(`\[\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?\]`)

// decodeLocalLyricsFile:.lrc 的字节转成文本。UTF-16 按 BOM 认;UTF-8 去掉 BOM;别的交给 decodeLyricBytes(不是 UTF-8 的行按
// GB18030 转,中文 .lrc 常是 GBK)。没有时间标签的不要:纯文本歌词对不上时间。
func decodeLocalLyricsFile(data []byte) (string, bool) {
	var text string
	switch {
	case bytes.HasPrefix(data, []byte{0xFF, 0xFE}), bytes.HasPrefix(data, []byte{0xFE, 0xFF}):
		big := data[0] == 0xFE
		body := data[2:]
		units := make([]uint16, 0, len(body)/2)
		for i := 0; i+1 < len(body); i += 2 {
			if big {
				units = append(units, uint16(body[i])<<8|uint16(body[i+1]))
			} else {
				units = append(units, uint16(body[i+1])<<8|uint16(body[i]))
			}
		}
		text = string(utf16.Decode(units))
	default:
		decoded, ok := decodeLyricBytes(bytes.TrimPrefix(data, []byte{0xEF, 0xBB, 0xBF}))
		if !ok {
			return "", false
		}
		text = decoded
	}
	text = strings.ReplaceAll(text, "\r\n", "\n")
	if !localFileLRCTimestamp.MatchString(text) {
		return "", false
	}
	return text, true
}

// localFileLyrics:正在放的这首同目录同名的 .lrc 的正文,没有(或读不出)时退到文件自己标签里的歌词
// (localFileEmbeddedLyrics);都没有为 false。
func localFileLyrics(artist, title string) (string, bool) {
	return localFileLyricsAt(localFileCurrentPath(artist, title))
}

// upcomingLocalFilePath:待播预取那一轮挂在 ctx 上的本地文件(withLocalFilePath),只对 readsUpcomingLocalFileLyrics 的播放器交出来,
// 别的为 ""。
func upcomingLocalFilePath(ctx context.Context, player string) string {
	if !readsUpcomingLocalFileLyrics(player) {
		return ""
	}
	p, _ := ctx.Value(localFilePathKey{}).(string)
	return p
}

// readsUpcomingLocalFileLyrics:待播预取那一轮就读本地文件旁的 .lrc、文件里的歌词的播放器。不读的话这首开播后要再来一轮升级
// 才换上:那一轮要等这首的预取跑完才起,自动升级关着时不起。只列实测过、待播带着文件路径的。见 02 章决策 326、329、333,09 章决策 554。
func readsUpcomingLocalFileLyrics(player string) bool {
	switch player {
	case playerAnyListen, playerVox, playerCog, playerPinePlayer, playerSeratoDJ, playerFoobar2000, playerIINA, playerSpotube:
		return true
	}
	return false
}

// upcomingLocalFileReadLimit:待播那首读目录、读标签最多等多久。文件在睡着的外置盘、断开的网络盘上时这一步可能卡很久,
// 本机类源在一轮里同步跑,预取又是一首跑完再起下一首,不设上限整条预取链都排在它后面。
var upcomingLocalFileReadLimit = 2 * time.Second

var (
	localFileReadsMu sync.Mutex
	// localFileReadsStuck:等超时、还没读完的文件。同一个文件再问时不另起一个读(卡住的盘上会越堆越多),直接算没有。
	localFileReadsStuck = map[string]bool{}
)

// localFileLyricsWithin:read(audio),最多等 limit,超时算没有、记一行;那个读在后台接着跑完,跑完之前同一个文件再问直接算没有。
// audio 为空为 false。见 02 章决策 333。
func localFileLyricsWithin(audio string, limit time.Duration, read func(string) (string, bool)) (string, bool) {
	if audio == "" {
		return "", false
	}
	localFileReadsMu.Lock()
	if localFileReadsStuck[audio] {
		localFileReadsMu.Unlock()
		return "", false
	}
	localFileReadsMu.Unlock()
	type result struct {
		text string
		ok   bool
	}
	done := make(chan result, 1)
	finished := false
	go func() {
		text, ok := read(audio)
		localFileReadsMu.Lock()
		finished = true
		delete(localFileReadsStuck, audio)
		localFileReadsMu.Unlock()
		done <- result{text, ok}
	}()
	timer := time.NewTimer(limit)
	defer timer.Stop()
	select {
	case r := <-done:
		return r.text, r.ok
	case <-timer.C:
		localFileReadsMu.Lock()
		if !finished {
			localFileReadsStuck[audio] = true
		}
		localFileReadsMu.Unlock()
		log.Printf("local file lyrics: reading next to %q took over %s, skipped", filepath.Base(audio), limit)
		return "", false
	}
}

// localFileLyricsAt:audio 这个文件同目录同名的 .lrc 的正文,没有时退到文件标签里的歌词;audio 为空、都没有为 false。
func localFileLyricsAt(audio string) (string, bool) {
	if audio == "" {
		return "", false
	}
	dir := filepath.Dir(audio)
	entries, err := os.ReadDir(dir)
	if err != nil {
		return "", false
	}
	names := make([]string, 0, len(entries))
	for _, e := range entries {
		if !e.IsDir() {
			names = append(names, e.Name())
		}
	}
	if name := localFileLyricsName(filepath.Base(audio), names); name != "" {
		if lrc, ok := readLocalLyricsFile(filepath.Join(dir, name)); ok {
			return lrc, true
		}
	}
	text, ok := localFileEmbeddedLyricsMemo(audio)
	if !ok {
		return "", false
	}
	return strings.ReplaceAll(text, "\r\n", "\n"), true
}

// localFileEmbeddedMemoMax:标签的结论最多记几个文件。待播预取会一次问好几首,别小于预取的首数。
const localFileEmbeddedMemoMax = 16

type localFileEmbeddedVerdict struct {
	modTime time.Time
	size    int64
	tags    localFileTags
	// used:最近一次读或命中的序号。记满时挤掉最久没用的那个,别整份清空(待播预取一次问好几首,会把正在放这首的也冲掉)。
	used uint64
}

var (
	localFileEmbeddedMemoMu  sync.Mutex
	localFileEmbeddedMemoed  = map[string]localFileEmbeddedVerdict{}
	localFileEmbeddedMemoSeq uint64
)

// localFileEmbeddedLyricsMemo:同 localFileEmbeddedLyrics,结论记在 localFileTagsMemo 里。
func localFileEmbeddedLyricsMemo(path string) (string, bool) {
	t := localFileTagsMemo(path)
	return t.lyrics, t.hasLyrics
}

// localFileTagsMemo:同 readLocalFileTags,结论按路径记下,文件的修改时间和大小没变就不再读。标签区要整块读
// (最多 16MB,常带封面),播放期间反复问、文件又可能在 NAS / 外置盘上,不能每次都读一遍;只 stat 一下。
func localFileTagsMemo(path string) localFileTags {
	info, err := os.Stat(path)
	if err != nil {
		return localFileTags{}
	}
	localFileEmbeddedMemoMu.Lock()
	m, seen := localFileEmbeddedMemoed[path]
	if seen && m.size == info.Size() && m.modTime.Equal(info.ModTime()) {
		localFileEmbeddedMemoSeq++
		m.used = localFileEmbeddedMemoSeq
		localFileEmbeddedMemoed[path] = m
		localFileEmbeddedMemoMu.Unlock()
		return m.tags
	}
	localFileEmbeddedMemoMu.Unlock()
	tags := readLocalFileTags(path)
	localFileEmbeddedMemoMu.Lock()
	if _, had := localFileEmbeddedMemoed[path]; !had && len(localFileEmbeddedMemoed) >= localFileEmbeddedMemoMax {
		oldest, oldestUsed := "", uint64(0)
		for p, v := range localFileEmbeddedMemoed {
			if oldest == "" || v.used < oldestUsed {
				oldest, oldestUsed = p, v.used
			}
		}
		delete(localFileEmbeddedMemoed, oldest)
	}
	localFileEmbeddedMemoSeq++
	localFileEmbeddedMemoed[path] = localFileEmbeddedVerdict{modTime: info.ModTime(), size: info.Size(), tags: tags, used: localFileEmbeddedMemoSeq}
	localFileEmbeddedMemoMu.Unlock()
	return tags
}

func readLocalLyricsFile(path string) (string, bool) {
	if info, err := os.Stat(path); err != nil || !info.Mode().IsRegular() || info.Size() == 0 || info.Size() > localFileLyricsMaxBytes {
		return "", false
	}
	data, err := os.ReadFile(path)
	if err != nil {
		noteFileErr("read", path, err)
		return "", false
	}
	return decodeLocalLyricsFile(data)
}

// localFileLyricsFor 给歌词检索用:reAMP 是当前播放器的同源(见 setNativeLyricSourcesForPlayer)、这首有同名 .lrc 时,
// 换成一份跟各歌词源同形的原始应答。身份就是正在放的这首,时长用它的;不是正在放的这首时读 upcoming(待播那一首的文件,
// upcomingLocalFilePath),为空就没有。
func localFileLyricsFor(artist, title string, durationSecs float64, upcoming string) (lyricSourceResult, bool) {
	if !isNativeLyricSource(localFileLyricsSource) {
		return lyricSourceResult{}, false
	}
	audio := localFileCurrentPath(artist, title)
	var lrc string
	var ok bool
	if audio != "" {
		lrc, ok = localFileLyricsAt(audio)
	} else {
		lrc, ok = localFileLyricsWithin(upcoming, upcomingLocalFileReadLimit, localFileLyricsAt)
	}
	if !ok {
		return lyricSourceResult{}, false
	}
	r := lyricSourceResult{source: localFileLyricsSource, matchTitle: title, matchArtist: artist, srcDur: durationSecs, identityFromLocalClient: true,
		credit: lyricsCreditInFile(lrc)}
	// 文件标签里只有不带时间的歌词:交成纯文本,打分恒 −1、不顶掉任何一份带时间的;各源都没有带时间的版本时由纯文本兜底
	// 采用(plainTextFallbackFor 排在网上的纯文本前面)。
	if !lyricTextIsMarkup(lrc) {
		r.lyr, r.plainOnly = lrc, !localFileLRCTimestamp.MatchString(lrc)
		return r, true
	}
	a, timed, ok := localFileMarkupLyrics(lrc)
	if !ok {
		slog.Info("local file lyrics: lyrics tag holds markup that is not lyrics, ignored", "title", title)
		return lyricSourceResult{}, false
	}
	r.lyr, r.yrc, r.tr, r.trLang, r.roma, r.bg, r.plainOnly = a.lrc, a.yrc, a.tr, a.trLang, a.roma, a.bg, !timed
	return r, true
}

// localFileProvider 把正在放的本地文件旁的歌词接到统一接口上:按播放器原样标签认正在放的这个文件(localFileLyricsFor),
// 不是放本地文件的播放器在放、这首没有同名 .lrc 也没有内嵌歌词时交空结果。
type localFileProvider struct{ desc *ProviderDescriptor }

func (p localFileProvider) Descriptor() *ProviderDescriptor { return p.desc }

func (p localFileProvider) Resolve(ctx context.Context, q ProviderQuery, env RoundEnv) SourceResult {
	artist, title, _ := env.IdentityFields()
	r, _ := localFileLyricsFor(artist, title, q.DurationSecs, upcomingLocalFilePath(ctx, env.PlayingPlayer()))
	return r
}

// localFileLyricsAvailableTTL:同一首的「有没有 .lrc」记多久。trackEnrichment 在播放期间反复调,不必每次读目录。
const localFileLyricsAvailableTTL = 30 * time.Second

var (
	localFileLyricsAvailMu   sync.Mutex
	localFileLyricsAvailMemo = map[string]struct {
		at time.Time
		ok bool
	}{}
)

// localFileLyricsAvailable:正用放本地文件的播放器放的这首,现在有没有同名 .lrc(见 localFileLyricsWorthRecheck)。
func localFileLyricsAvailable(bundleID, artist, title string) bool {
	if !playsLocalFiles(bundleID) {
		return false
	}
	audio := localFileCurrentPath(artist, title)
	if audio == "" {
		return false
	}
	now := time.Now()
	localFileLyricsAvailMu.Lock()
	if m, ok := localFileLyricsAvailMemo[audio]; ok && now.Sub(m.at) < localFileLyricsAvailableTTL {
		localFileLyricsAvailMu.Unlock()
		return m.ok
	}
	localFileLyricsAvailMu.Unlock()
	// 只认带时间的:只有纯文本的不值得为它重来一轮(纯文本兜底在补歌词那条路上照样会采用)。
	text, ok := localFileLyrics(artist, title)
	ok = ok && localFileLyricsTimed(text)
	localFileLyricsAvailMu.Lock()
	for k, m := range localFileLyricsAvailMemo {
		if now.Sub(m.at) >= localFileLyricsAvailableTTL {
			delete(localFileLyricsAvailMemo, k)
		}
	}
	localFileLyricsAvailMemo[audio] = struct {
		at time.Time
		ok bool
	}{now, ok}
	localFileLyricsAvailMu.Unlock()
	return ok
}

// localFileLyricsRechecked:这次进程里已经为同名 .lrc 重来过的条目。只在 enrichMu 里读写。
var localFileLyricsRechecked = map[string]bool{}

// localFileLyricsRecheckOnce:同 kkboxLyricsRecheckOnce。调用方持有 enrichMu。
func localFileLyricsRecheckOnce(key string) bool {
	if localFileLyricsRechecked[key] {
		return false
	}
	localFileLyricsRechecked[key] = true
	return true
}

// localFileLyricsWorthRecheck:同 amazonLyricsWorthRecheck。条目当初没见过这份候选(不是用这类播放器放着解析的,或者 .lrc 是后来
// 才放进去的),现在正用它放、有同名 .lrc → 值得重来一次(retryLyricsUpgrade,分数严格更高才替换)。
func localFileLyricsWorthRecheck(e enrichEntry, bundleID string, pinned, autoUpgrade, available bool) bool {
	if !playsLocalFiles(bundleID) || !autoUpgrade || pinned || e.ManualLyrics || e.Instrumental || !available {
		return false
	}
	// 开着「优先用歌曲文件自带的歌词」、现存的不是文件自带的:见过也再来一次(开关是后来才打开的),一次进程里每首只来一次
	// (localFileLyricsRecheckOnce)。
	if features().PreferLocalFileLyrics && e.LyricsSource != localFileLyricsSource {
		return e.LyricsRetryCount < lyricsRetryMaxAttempts
	}
	if slices.Contains(e.LyricsSourcesSeen, localFileLyricsSource) || slices.Contains(e.LyricsSourcesResponded, localFileLyricsSource) {
		return false
	}
	if e.LyricsDecision != nil && slices.Contains(e.LyricsDecision.SourcesResponded, localFileLyricsSource) {
		return false
	}
	return e.LyricsRetryCount < lyricsRetryMaxAttempts
}

// 同一首的几份文件(标签、时长都一样,共用一条歌词缓存)前后接着放时,歌词取自本地文件的条目跟着正在放的那个文件走:
// 每换一个文件只读一次它旁边的歌词(这一轮只问 localfile,不联网),上屏看得出差别才换上;用户手改 / 采纳过的、校准过时间轴的
// 不换。同一首换文件不算换歌,poller 每拍问 localFileLyricsFollowPending,是就调一次 trackEnrichment 起这一轮。见 09 章决策 514。

// localFileLyricsFollowed:这一进程里每条已经按哪个文件核过歌词。调用方持 enrichMu。
var localFileLyricsFollowed = map[string]string{}

// localFileLyricsFollowPath:正用放本地文件的播放器放这首(歌手、歌名按播放器原样报的)时它的文件,否则 ""。
func localFileLyricsFollowPath(bundleID, artist, title string) string {
	if !playsLocalFiles(bundleID) {
		return ""
	}
	return localFileCurrentPath(artist, title)
}

// localFileLyricsFollowWanted:条目的歌词取自本地文件、不是用户手改或采纳的、没标纯音乐。
func localFileLyricsFollowWanted(e enrichEntry) bool {
	return e.LyricsSource == localFileLyricsSource && !e.ManualLyrics && !e.Instrumental
}

// localFileLyricsFollowDueLocked:这条要不要按 path 这个文件核一次歌词。校准过的(pinned)不换,直接记成这个文件核过。
// 调用方持 enrichMu。
func localFileLyricsFollowDueLocked(key string, e enrichEntry, path string, pinned bool) bool {
	if path == "" || !localFileLyricsFollowWanted(e) || localFileLyricsFollowed[key] == path {
		return false
	}
	if pinned {
		localFileLyricsFollowed[key] = path
		return false
	}
	return true
}

// localFileLyricsFollowPending:正在播的这首歌词取自本地文件,App 此刻报的文件还没核过,也没有别的后台任务占着这条。
func localFileLyricsFollowPending() bool {
	_, _, _, path := localFileCurrentTrack()
	cur := enrichPlayingKey.Load()
	if path == "" || cur == nil {
		return false
	}
	enrichMu.Lock()
	defer enrichMu.Unlock()
	e, ok := enrichCache[*cur]
	return ok && localFileLyricsFollowWanted(e) && localFileLyricsFollowed[*cur] != path && !enrichInflight[*cur]
}

// localFileLyricsFollowOpts:按新文件核歌词那一轮的参数(retryLyricsUpgradeWith)。
func localFileLyricsFollowOpts() lyricsRescoreOpts {
	return lyricsRescoreOpts{followLocalFile: true, onlySources: []string{localFileLyricsSource}, reasons: "localfile-switch"}
}

// localFileLyricsFollowSwaps:按新文件读出的冠军(picked)要不要换掉条目里这份:两边都是本地文件那份、上屏看得出差别
// (lyricsCandidateAddsNothingShown 为假)。两个文件的歌词一样时不换,屏上不重排。
func localFileLyricsFollowSwaps(e enrichEntry, picked *scoredLyricCandidateResult) bool {
	if picked == nil || picked.Source != localFileLyricsSource || !localFileLyricsFollowWanted(e) {
		return false
	}
	return !lyricsCandidateAddsNothingShown(e, *picked)
}
