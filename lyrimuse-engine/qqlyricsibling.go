package main

import (
	"context"
	"log"
	"math"
	"sort"
)

// ---- 挑中的那条没挂词时,换同一段录音的兄弟条目取词 ----
//
// QQ 上同一段录音常有好几条(原专辑、精选集、合辑各一条),挑中的那条没挂词时,同一批搜索结果里同名同长的另一条可能有。
// 做法同网易云(neteaseLyricSiblings,09 章决策 418),见 09 章决策 419。

// qqLyricSiblingMaxFetches:挑中的那条没挂词时,最多再为几条兄弟条目取词。
const qqLyricSiblingMaxFetches = 2

// qqLyricSiblingMaxDiffSecs:兄弟条目跟挑中那条的自报时长最多差多少秒(QQ 的时长是整秒,等于要求相同)。
const qqLyricSiblingMaxDiffSecs = 0.5

// qqLyricSiblings:挑中的那条(chosenMid,QQ 上的名字 chosenName、自报时长 chosenSecs)没挂词时,items 里可能是同一段
// 录音的别的条目。判据:跟 chosenName 逐字同名(lyricTitleSameName)、歌手过严格档(qqArtistOK)、按本地歌名和专辑过版本
// 偏好同一把尺子(versionTagsMismatchIgnoringLanguage,忽略语种标记;本地时长 localSecs 跟它差 1% 以内、专辑对得上的同一次录音
// 照打分层豁免,sameRecordingDespiteVersionTagsIgnoringLanguage)、自报时长跟挑中那条差不超过 qqLyricSiblingMaxDiffSecs。
// 按时长差从小到大、打平按搜索排序,最多 qqLyricSiblingMaxFetches 条。挑中那条没有时长时不找。
func qqLyricSiblings(items []qqSearchItem, chosenMid, chosenName string, chosenSecs float64, artist, title, album string, localSecs float64) []qqSearchItem {
	if chosenMid == "" || chosenSecs <= 0 {
		return nil
	}
	type sibling struct {
		it   qqSearchItem
		diff float64
	}
	var found []sibling
	seen := map[string]bool{chosenMid: true}
	for _, it := range items {
		if it.Mid == "" || seen[it.Mid] || it.Interval <= 0 {
			continue
		}
		diff := math.Abs(it.Interval - chosenSecs)
		if diff > qqLyricSiblingMaxDiffSecs || !lyricTitleSameName(it.Name, chosenName) || !qqArtistOK(true, it.Singer, artist) ||
			versionTagsMismatchIgnoringLanguage(title, album, it.Name, it.Album, true) &&
				!sameRecordingDespiteVersionTagsIgnoringLanguage(title, album, localSecs, it.Name, it.Album, it.Interval, true) {
			continue
		}
		seen[it.Mid] = true
		found = append(found, sibling{it, diff})
	}
	sort.SliceStable(found, func(i, j int) bool { return found[i].diff < found[j].diff })
	if len(found) > qqLyricSiblingMaxFetches {
		found = found[:qqLyricSiblingMaxFetches]
	}
	out := make([]qqSearchItem, 0, len(found))
	for _, f := range found {
		out = append(out, f.it)
	}
	return out
}

// qqLyricsMissing:挑中那条取回来的两份(整行接口 line、逐字接口 qrc)合起来算不算「这条没挂词」:最后交出去的整行(含 QRC
// 压出来的、纯文本)只有署名、逐字为空,整行接口也说没有(qqTrackFoundNoLyrics)。判成纯音乐的整行结果不带「没有」,不算。
func qqLyricsMissing(line qqLyricResult, qrc qqQRCResult) bool {
	lyr := qqLineLyric(line, qrc)
	if lyr == "" {
		lyr = qqPlainLyric(line, qrc)
	}
	return qqTrackFoundNoLyrics(line.trackFoundNoLyrics, lyr, qrc.yrc)
}

// qqSiblingLineUsable:兄弟条目的整行歌词能不能顶上:有带时间的正文,不是只有署名,不是纯音乐。
func qqSiblingLineUsable(l qqLyricResult) bool {
	return !l.instrumental && isTimedLRC(l.lrc) && !isCreditOnlyLRC(l.lrc)
}

// qqLyricsWithSibling:挑中的那条(mid)取回来的 line / qrc 没挂词(qqLyricsMissing)、也没标成无人声时,挨个问兄弟条目的整行
// 歌词,第一份能用的(qqSiblingLineUsable)顶上,再取它的逐字、译文、罗马音;都不行就原样交回。每条兄弟先只问整行,
// 没词就不再问它的逐字,最多 qqLyricSiblingMaxFetches 条。
//
// 兄弟条目从 match.searchItems(挑出这一条时搜回来的那批)里找;本机曲库认出的身份没有那批结果,按「歌手 歌名」补搜一次
// (qqSearchSongs,查询串有缓存)。只换歌词,身份、封面、链接、时长、语种、曲目 ID 照旧是挑中那条的(调用方只拿这两份)。
func qqLyricsWithSibling(ctx context.Context, match qqMusicMatch, mid string, q ProviderQuery, line qqLyricResult, qrc qqQRCResult) (qqLyricResult, qqQRCResult) {
	if mid == "" || !qqLyricsMissing(line, qrc) {
		return line, qrc
	}
	meta := qqSongMetaCachedOnly(mid)
	if meta.id != 0 && meta.language == qqLanguagePureMusic {
		return line, qrc
	}
	chosenSecs := match.interval
	if chosenSecs <= 0 {
		chosenSecs = meta.interval
	}
	if chosenSecs <= 0 {
		return line, qrc
	}
	items := match.searchItems
	if items == nil {
		log.Printf("qq: song %s has no lyrics and no search results to look for a sibling entry in, searching %q", mid, q.Artist+" "+q.SourceTitle)
		items, _ = qqSearchSongs(ctx, qqSearchQueries(q.Artist, q.SourceTitle), q.SourceTitle)
	}
	for _, s := range qqLyricSiblings(items, mid, match.title, chosenSecs, q.Artist, q.SourceTitle, q.Album, q.DurationSecs) {
		l := qqLyric(ctx, s.Mid)
		if !qqSiblingLineUsable(l) {
			continue
		}
		log.Printf("qq: song %s has no lyrics, using those of song %s (same title, artist and duration)", mid, s.Mid)
		return l, qqQRCLyric(ctx, s.Mid, q.Artist, q.SourceTitle, q.Album, q.DurationSecs)
	}
	return line, qrc
}
