package main

import (
	"strings"
	"sync"
)

// lyricsRecheck:trackEnrichment 这一拍里「已经有词、值得再全源搜一轮」的各个理由。它们起的是同一件事
// (retryLyricsUpgrade,分数严格更高才换),一轮搜索按这一刻的专辑、时长、videoId、播放器把它们一起覆盖,
// 所以起一轮就把这一刻成立的「只来一次」的理由都记成用过了。别拆成一个理由一个分支:几个理由同时成立时
// 会一拍起一轮,接连几轮输入相同、候选一模一样。见 09 章决策 182。
type lyricsRecheck struct {
	// listedAlbum:YouTube Music 登记的专辑判出来了,这份词最近一轮没带着它搜(见 listedAlbumLyricsWorthRecheck)。
	listedAlbum bool
	// kkbox:KKBOX 自己的词在这首被预解析之后才有(见 kkboxLyricsWorthRecheck)。
	kkbox bool
	// amazon:这首当初不是用 Amazon Music 放着解析的,它本地现在有词(见 amazonLyricsWorthRecheck)。
	amazon bool
	// spotify:这首最近一轮没问过 Spotify 本地缓存,它现在有词(见 spotifyLyricsWorthRecheck)。
	spotify bool
	// kaset:这份词最近一轮没按这一版的 videoId 问过 Kaset 自家那个源(见 kasetLyricsWorthRecheck)。
	kaset bool
	// localFile:这首当初没见过正在放的本地文件同名的 .lrc,现在有(见 localFileLyricsWorthRecheck)。
	localFile bool
	// lxMusic:这首当初没见过洛雪存下的原版歌词,现在有(见 lxMusicLyricsWorthRecheck)。
	lxMusic bool
	// anyListen:这首当初没见过 any-listen 歌词库里的那份,现在有(见 anyListenLyricsWorthRecheck)。
	anyListen bool
	// ytmRs:这首当初没见过 ytm-rs 给下载的歌存下的那份,现在有(见 ytmRsLyricsWorthRecheck)。
	ytmRs bool
	// masked:当前歌词里有被打码的词(见 maskedLyricsWorthRecheck)。
	masked bool
	// retry:升级重试 —— 有源缺席、同源落选、时长对不上(见 needsLyricsRetry)。它没有「只来一次」的记录,
	// 靠条目上的重试时间节流。
	retry bool
}

// lyricsRecheckScene:判这几个理由用的这一拍现场,trackEnrichment 算好传进来(几个播放器缓存里有没有词在锁外算)。
type lyricsRecheckScene struct {
	album, bundleID, kasetVideoID            string
	pinned, wrongDuration                    bool
	kkboxLyrics, amazonLyrics, spotifyLyrics bool
	localFileLyrics, lxMusicLyrics           bool
	anyListenLyrics, ytmRsLyrics             bool
}

// lyricsRecheckForLocked:这一拍成立的理由。「只来一次」的那几个这次进程里用过了就不算。调用方持有 enrichMu。
func lyricsRecheckForLocked(key string, e enrichEntry, s lyricsRecheckScene) lyricsRecheck {
	auto := features().LyricsAutoUpgrade
	return lyricsRecheck{
		listedAlbum: listedAlbumLyricsWorthRecheck(e, s.album, s.pinned, auto) && !listedAlbumLyricsRechecked[key],
		kkbox:       kkboxLyricsWorthRecheck(e, s.bundleID, s.pinned, auto, s.kkboxLyrics) && !kkboxLyricsRechecked[key],
		amazon:      amazonLyricsWorthRecheck(e, s.bundleID, s.pinned, auto, s.amazonLyrics) && !amazonLyricsRechecked[key],
		spotify:     spotifyLyricsWorthRecheck(e, s.bundleID, s.pinned, auto, s.spotifyLyrics) && !spotifyLyricsRechecked[key],
		kaset: kasetLyricsWorthRecheck(e, s.bundleID, s.kasetVideoID, kasetAudioVideoIDFor(s.kasetVideoID), s.pinned, auto,
			lyricSourceEnabled("lyricfind")) && !kasetLyricsRechecked[key],
		localFile: localFileLyricsWorthRecheck(e, s.bundleID, s.pinned, auto, s.localFileLyrics) && !localFileLyricsRechecked[key],
		lxMusic:   lxMusicLyricsWorthRecheck(e, s.bundleID, s.pinned, auto, s.lxMusicLyrics) && !lxMusicLyricsRechecked[key],
		anyListen: anyListenLyricsWorthRecheck(e, s.bundleID, s.pinned, auto, s.anyListenLyrics) && !anyListenLyricsRechecked[key],
		ytmRs:     ytmRsLyricsWorthRecheck(e, s.bundleID, s.pinned, auto, s.ytmRsLyrics) && !ytmRsLyricsRechecked[key],
		masked:    maskedLyricsWorthRecheck(e, s.pinned, auto) && !maskedLyricsRechecked[key],
		retry:     needsLyricsRetry(e, s.wrongDuration, s.pinned, auto),
	}
}

func (r lyricsRecheck) due() bool {
	return r.listedAlbum || r.kkbox || r.amazon || r.spotify || r.kaset || r.localFile || r.lxMusic || r.anyListen || r.ytmRs || r.masked || r.retry
}

// consumeLocked:为这一刻成立的理由起了一轮,把其中「只来一次」的都记成这次进程里用过了。只记成立的那几个:
// 这一拍还不成立的理由(登记专辑没判出来、MV 还没配上音轨版本)以后成立了照常再来。调用方持有 enrichMu。
func (r lyricsRecheck) consumeLocked(key string) {
	if r.listedAlbum {
		listedAlbumLyricsRecheckOnce(key)
	}
	if r.kkbox {
		kkboxLyricsRecheckOnce(key)
	}
	if r.amazon {
		amazonLyricsRecheckOnce(key)
	}
	if r.spotify {
		spotifyLyricsRecheckOnce(key)
	}
	if r.kaset {
		kasetLyricsRecheckOnce(key)
	}
	if r.localFile {
		localFileLyricsRecheckOnce(key)
	}
	if r.lxMusic {
		lxMusicLyricsRecheckOnce(key)
	}
	if r.anyListen {
		anyListenLyricsRecheckOnce(key)
	}
	if r.ytmRs {
		ytmRsLyricsRecheckOnce(key)
	}
	if r.masked {
		maskedLyricsRechecked[key] = true
	}
}

// String:成立的理由,逗号分隔,记进这一轮决策日志那一行(reasons=)。
func (r lyricsRecheck) String() string {
	var out []string
	for _, x := range []struct {
		on   bool
		name string
	}{
		{r.listedAlbum, "listed-album"}, {r.kkbox, "kkbox"}, {r.amazon, "amazon"},
		{r.spotify, "spotify"}, {r.kaset, "kaset"}, {r.localFile, "localfile"}, {r.lxMusic, "lxmusic"}, {r.anyListen, "anylisten"},
		{r.ytmRs, "ytmrs"},
		{r.masked, "masked"},
		{r.retry, "retry"},
	} {
		if x.on {
			out = append(out, x.name)
		}
	}
	return strings.Join(out, ",")
}

// 洛雪、any-listen 本机歌词「现在有没有」(lxMusicLyricsAvailable、anyListenLyricsAvailable)每查一次要起几个 sqlite3 子进程,
// 只有补查(lxMusic / anyListen 那两个理由)用得到。trackEnrichment 在锁外先查、锁里才知道条目值不值得补查,所以按上一拍锁里
// 的结论决定这一拍查不查:条目已经见过它那份、这次进程里已经为它补查过、关了自动升级、选定了源这些情况下不再查。新的一首
// 没有结论,照查。见 02 章决策 333。
var (
	storedPlayerLyricsWantMu sync.Mutex
	storedPlayerLyricsWant   = map[string]bool{}
	// storedPlayerLyricsQueries:为补查真的去查过几次(单测数次数用)。
	storedPlayerLyricsQueries int
)

const storedPlayerLyricsWantMax = 256

func storedPlayerLyricsWantKey(bundleID, artist, title string) string {
	return bundleID + "\x00" + artist + "\x00" + title
}

// storedPlayerLyricsAvailable:正在放的这首,洛雪 / any-listen 本机现在有没有词;上一拍判过不值得补查的不查、算没有。
func storedPlayerLyricsAvailable(bundleID, artist, title string, durationSecs float64) (lxMusic, anyListen bool) {
	if bundleID != lxMusicBundleID && bundleID != anyListenBundleID {
		return false, false
	}
	storedPlayerLyricsWantMu.Lock()
	want, known := storedPlayerLyricsWant[storedPlayerLyricsWantKey(bundleID, artist, title)]
	storedPlayerLyricsWantMu.Unlock()
	if known && !want {
		return false, false
	}
	storedPlayerLyricsWantMu.Lock()
	storedPlayerLyricsQueries++
	storedPlayerLyricsWantMu.Unlock()
	return lxMusicLyricsAvailable(bundleID, artist, title, durationSecs), anyListenLyricsAvailable(bundleID, artist, title, durationSecs)
}

// noteStoredPlayerLyricsWantLocked:记下这一首下一拍还要不要查(本机有词时补查会不会起)。分支链之后调,用过的补查已经记进
// lxMusicLyricsRechecked / anyListenLyricsRechecked。调用方持有 enrichMu。
func noteStoredPlayerLyricsWantLocked(key string, e enrichEntry, bundleID, artist, title string, pinned bool) {
	if bundleID != lxMusicBundleID && bundleID != anyListenBundleID {
		return
	}
	auto := features().LyricsAutoUpgrade
	want := (lxMusicLyricsWorthRecheck(e, bundleID, pinned, auto, true) && !lxMusicLyricsRechecked[key]) ||
		(anyListenLyricsWorthRecheck(e, bundleID, pinned, auto, true) && !anyListenLyricsRechecked[key])
	k := storedPlayerLyricsWantKey(bundleID, artist, title)
	storedPlayerLyricsWantMu.Lock()
	if _, had := storedPlayerLyricsWant[k]; !had && len(storedPlayerLyricsWant) >= storedPlayerLyricsWantMax {
		clear(storedPlayerLyricsWant)
	}
	storedPlayerLyricsWant[k] = want
	storedPlayerLyricsWantMu.Unlock()
}
