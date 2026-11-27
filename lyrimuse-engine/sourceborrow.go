package main

import (
	"context"
	"log"
)

// 借歌词来源的接口做找歌词以外的事:认这是哪首歌、哪位歌手,拼歌曲页链接,给封面兜底,取专辑曲目表。来源在设置里关着时
// 这些也不向它发请求:手上已有的缓存照用,读不到就当没有。发请求之前先问 lyricSourceBorrowAllowed,别在借用点各写各的
// lyricSourceEnabled:这里顺带留痕。只认开关不看冷却,冷却中的来源照各接口自己的退避走。见 09 章决策 478。

// 借用的名目,连同源名记进判决的 borrows_off(「源名:名目」)和日志。
const (
	sourceBorrowTitleReverse = "title-reverse"     // 标题反查:同专辑曲目表、歌手泛搜、按歌词搜
	sourceBorrowArtistName   = "artist-name"       // 歌手名建议
	sourceBorrowRecording    = "recording"         // 按 ISRC、目录 id 认录音:原产地的曲名和署名、演唱语言
	sourceBorrowIdentity     = "identity-by-title" // 播放器没报歌手时按歌名认人
	sourceBorrowSongLink     = "song-link"         // 歌曲页链接,专辑页、歌手页用的 id
	sourceBorrowCover        = "cover"             // 封面兜底
	sourceBorrowAlbumTracks  = "album-tracks"      // 专辑预取的曲目表
)

// lyricSourceBorrowAllowed:source 在设置里开着才许借它的接口做 use 这件事。关着时返回 false,把「source:use」记进这一轮的
// 查询记录(lyricQueryLog,落到判决的 borrows_off;没挂就不记),同一轮同一项只打一行日志。别记进 lyricSourceRound 的
// 跳过名单:那是冷却缺席的账,记进去的源会被补搜。
func lyricSourceBorrowAllowed(ctx context.Context, source, use string) bool {
	if lyricSourceEnabled(source) {
		return true
	}
	if lyricQueryLogFrom(ctx).noteBorrowOff(source + ":" + use) {
		log.Printf("lyrics: %s is switched off in the lyric source list, not asked for %s", source, use)
	}
	return false
}
