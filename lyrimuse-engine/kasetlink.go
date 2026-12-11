package main

import "sync"

// Kaset、Pear Desktop、ytm-rs 放的这首在 YouTube Music 上的歌曲页。App 把播放器报的 videoId 经播放状态带过来
// (`track.youtube_music_video_id`),这里记下这一拍的曲目,解析歌词那一轮按歌名歌手认出是同一首才拼成链接存进缓存。
// 名字里的 kaset 是先接它留下的;按 videoId 做的事 Kaset 和 Pear 一样(Pear 的 videoId 来自它的本机接口,见 02 章决策 226)。
// ytm-rs 的 videoId 来自它遥控接口的视频封面,没有时引擎按它存的会话快照认(ytmRsVideoIDFor),只用来认播客单集和拼歌曲页
// 链接(notedVideoIDFor),别的按 videoId 做的事不对它开,它记下的歌曲页另标只当链接用(applyYouTubeMusicURL),见 02 章决策 354。

// youtubeMusicClient:这个播放器放的是 YouTube Music 曲库、带得来 videoId,按 videoId 做的事全开。
func youtubeMusicClient(bundleID string) bool {
	return bundleID == kasetBundleID || bundleID == pearDesktopBundleID
}

// carriesYouTubeMusicVideoID:这个播放器的当前曲目带得来 videoId(youtubeMusicClient 那两家加 ytm-rs)。
func carriesYouTubeMusicVideoID(bundleID string) bool {
	return youtubeMusicClient(bundleID) || bundleID == ytmRsBundleID
}

var (
	kasetCurrentMu sync.Mutex
	// kasetCurrentTrack:App 此刻报的那首(播放器、歌手 / 歌名 + videoId)。
	kasetCurrentTrack struct{ bundleID, artist, title, videoID string }
)

// noteKasetCurrentTrack 记下 App 这一拍报的当前曲目。不是带 videoId 的播放器、或者没带 videoId 就清空。
func noteKasetCurrentTrack(bundleID, artist, title, videoID string) {
	if !carriesYouTubeMusicVideoID(bundleID) || videoID == "" {
		bundleID, artist, title, videoID = "", "", "", ""
	}
	kasetCurrentMu.Lock()
	defer kasetCurrentMu.Unlock()
	kasetCurrentTrack.bundleID, kasetCurrentTrack.artist, kasetCurrentTrack.title, kasetCurrentTrack.videoID = bundleID, artist, title, videoID
}

// youtubeMusicWatchURL:videoId 换成 YouTube Music 歌曲页。videoId 是 11 位字母数字加 `-` `_`,别的形状不给
// (App 侧 PlatformLinks.youtubeMusicWatchURL 同一道闸)。
func youtubeMusicWatchURL(videoID string) string {
	if len(videoID) != 11 {
		return ""
	}
	for _, c := range videoID {
		if !(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
			return ""
		}
	}
	return "https://music.youtube.com/watch?v=" + videoID
}

// kasetVideoIDFor:正用 Kaset 或 Pear Desktop 放、而且这一拍记下了这首的 videoId,返回它(认这一首的规则见 notedVideoIDFor)。
func kasetVideoIDFor(bundleID, artist, title string) string {
	if !youtubeMusicClient(bundleID) {
		return ""
	}
	return notedVideoIDFor(bundleID, artist, title)
}

// notedVideoIDFor:正用带 videoId 的播放器放、而且这一拍记下了这首的 videoId,返回它。解析那一轮拿到的歌名已经过 normEnrichTitle
// (MV 标记这类尾巴剥掉了),App 报的是原样的,两边都归一了再比。只给认播客单集、拼歌曲页链接和读 ytm-rs 本机歌词
// (ytmRsNotedVideoID)用,别的走 kasetVideoIDFor。
func notedVideoIDFor(bundleID, artist, title string) string {
	if !carriesYouTubeMusicVideoID(bundleID) {
		return ""
	}
	kasetCurrentMu.Lock()
	defer kasetCurrentMu.Unlock()
	return notedVideoIDLocked(artist, title)
}

// notedVideoIDLocked:记下的那首跟 artist / title 是同一首时它的 videoId。调用方持有 kasetCurrentMu。
func notedVideoIDLocked(artist, title string) string {
	if kasetCurrentTrack.artist != artist || normEnrichTitle(kasetCurrentTrack.title) != normEnrichTitle(title) {
		return ""
	}
	return kasetCurrentTrack.videoID
}

// kasetListedAlbumFor:Kaset 放的这一版(videoId)判出来的专辑(判法见 kasetalbum.go);MV 版本、没有专辑、还没问齐
// 都是空。playedSecs / artist / title 是这一拍的时长和身份。
func kasetListedAlbumFor(videoID string, playedSecs float64, artist, title string) string {
	v, settled := kasetAlbumVerdictFor(videoID, playedSecs, artist, title)
	if !settled {
		return ""
	}
	return v.album
}

// applyYouTubeMusicURL:把这一拍认出的歌曲页记进条目,返回有没有改。linkOnly(ytm-rs)只在条目还没有歌曲页、或者存着的
// 也只当链接用时写,记成只当链接用;Kaset、Pear Desktop 的照常盖,并清掉那个标记。
func applyYouTubeMusicURL(e *enrichEntry, url string, linkOnly bool) bool {
	if url == "" {
		return false
	}
	if linkOnly {
		if e.YouTubeMusicURL == url || (e.YouTubeMusicURL != "" && !e.YouTubeMusicLinkOnly) {
			return false
		}
		e.YouTubeMusicURL, e.YouTubeMusicLinkOnly = url, true
		return true
	}
	if e.YouTubeMusicURL == url && !e.YouTubeMusicLinkOnly {
		return false
	}
	e.YouTubeMusicURL, e.YouTubeMusicLinkOnly = url, false
	return true
}

// youtubeMusicTrackURLFor:正放的这首的 YouTube Music 歌曲页(认这一首的规则见 notedVideoIDFor)。
func youtubeMusicTrackURLFor(bundleID, artist, title string) string {
	return youtubeMusicWatchURL(notedVideoIDFor(bundleID, artist, title))
}

// ytmRsNotedVideoID:这一拍记下的是 ytm-rs 报的这一首时,它的 videoId(认法见 notedVideoIDFor、决策 354 的两条来路)。
// 记下的是别的播放器的就为空,不拿 Kaset、Pear 的 id 去找 ytm-rs 的文件。
func ytmRsNotedVideoID(artist, title string) string {
	kasetCurrentMu.Lock()
	defer kasetCurrentMu.Unlock()
	if kasetCurrentTrack.bundleID != ytmRsBundleID {
		return ""
	}
	return notedVideoIDLocked(artist, title)
}
