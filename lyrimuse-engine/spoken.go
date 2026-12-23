package main

import "time"

// spokenVerdictWait:QQ 音乐、酷我、波点新的一条,是不是有声节目的结论最多等这么久(见 awaitsSpokenVerdict)。QQ 要等 App 先拿到
// 这一首的 QQ 歌曲页、再问一次歌曲详情,一秒左右;酷我是引擎问两次酷我的接口,波点问一次。
const spokenVerdictWait = 4 * time.Second

// awaitsSpokenVerdict:这一拍是 QQ 音乐、Spotify 网页版,App 还没给出这一条是不是有声节目的结论,或者是酷我、波点,引擎还在问
// (playerSpokenPending),而且离开播还不到 spokenVerdictWait。这期间正在播放和待播预取先等;歌词照常解析,Spotify 网页版的结果
// 先扣着不写缓存(enrichhold.go)。见 02 章决策 118、268、384。
func awaitsSpokenVerdict(s snapshot, startedAt, now time.Time) bool {
	if now.Sub(startedAt) >= spokenVerdictWait {
		return false
	}
	return s.SpokenPending || playerSpokenPending(s)
}

// spotifyEpisode:这一条是 Spotify 的播客单集。桌面版按 bundle 认;网页版挂在浏览器名下,而浏览器的会话里 App 只给 Spotify 单集
// 写 spoken,别的写 spoken 的都是登记过的播放器。
func (s snapshot) spotifyEpisode() bool {
	return s.Spoken && (s.Bundle == spotifyBundleID || !isKnownPlayerBundleID(s.Bundle))
}

// episodeUndecided:Spotify 网页版这一条是歌还是单集还没认出来。QQ 音乐的「还在判」不算:有声节目的字幕也要搜、要存。
func (s snapshot) episodeUndecided() bool {
	return s.SpokenPending && !isKnownPlayerBundleID(s.Bundle)
}

// playerMarksSpoken:播放器把这一首记成有声内容(酷狗:sqlite 那份队列里它是听书条目,见 kugouPlayingSongInfo;酷我:会话没报专辑、
// 酷我把它所在的专辑登记成长音频,见 kuwoSpokenVerdict;波点:它本机记的那张专辑是这样登记的,见 kuwoAlbumSpokenVerdict);歌手栏装字幕的听书播放器(playerSubtitlesInArtist)放的整段都是有声内容,
// 「播客」报过来的单集(带本机文字稿的,见 applepodcaststranscript.go)同样。
// 开播那一拍同步判,正在播放、待播预取之前就有结论,不等 App;酷我、波点的结论在后台问,没到之前见 playerSpokenPending。跟 trackEnrichment
// 用同一组参数,结果走 playerCatalogIDsFor 的记忆,随后那次取 id 不再读一遍。见 02 章决策 195、268。
func playerMarksSpoken(s snapshot) bool {
	if playerSubtitlesInArtist[s.Bundle] || s.Bundle == applePodcastsBundleID {
		return true
	}
	return (s.Bundle == kugouMusicBundleID || kuwoAlbumMarksSpoken(s.Bundle)) &&
		playerCatalogIDsFor(s.Bundle, s.Artist, s.Title, s.Album, s.lyricsDurationSecs()).spoken
}

// kuwoAlbumMarksSpoken:是不是说话类内容按酷我登记的专辑认的播放器(kuwospoken.go)。结论在后台问,会话中途才到。
func kuwoAlbumMarksSpoken(bundleID string) bool {
	return bundleID == kuwoMusicBundleID || bundleID == bodianMusicBundleID
}

// playerSpokenPending:酷我、波点这一首是不是有声内容还在后台问(kuwospoken.go)。
func playerSpokenPending(s snapshot) bool {
	return kuwoAlbumMarksSpoken(s.Bundle) &&
		playerCatalogIDsFor(s.Bundle, s.Artist, s.Title, s.Album, s.lyricsDurationSecs()).spokenPending
}
