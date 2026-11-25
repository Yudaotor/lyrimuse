package main

import (
	"log"
	"slices"
	"strings"
)

// 存量里冠军的身份现在过不了闸的两类条目,由 resetContradictedIdentityLyrics 清掉重新自动匹配:
//   - 标题反查的歌手泛搜、同专辑曲目表只凭时长改写了曲名,改写后的曲名跟本地曲名是同一种字母文字、一个词都不共享
//     (titleSearchContradicts 多认了西里尔、希腊字母,也管到了同专辑曲目表那一路);
//   - 冠军的歌手跟本地歌手对不上,只是包含了某个别名轮署名归一后只剩一个字的写法(looseArtistContains 不再认);
//   - QQ、酷狗后备闸只凭专辑和时长挑的那一档挑出的曲目,歌名跟本地明摆着两首歌(albumPickTitleContradicts 不再收)。
//
// 水位 v2 起拉丁字母对西里尔 / 希腊字母的改写也按读音判。见 09 章决策 450、452。

const (
	migrationContradictedIdentity        = "contradicted_identity_lyrics"
	migrationContradictedIdentityVersion = 2
)

// lyricsWinnerIdentityContradicted:产生现在这份歌词的那一槽判决(d,要带明细)里冠军就是现在的来源,而且:
//   - 冠军来自歌手泛搜、同专辑曲目表改写曲名之后那一轮(RetryMethod),改写后的曲名跟本地曲名明摆着两首歌
//     (歌手泛搜按 titleSearchContradicts,同专辑曲目表按 albumPickTitleContradicts;同专辑曲目表那一路有近似歌名佐证的,
//     两个曲名本来就共享词);或者
//   - 冠军是没改写曲名、不是从同一首歌别的写法同步或拿别的写法搜来的(出处不是 song-entity-share)QQ / 酷狗候选,它的歌名过不了本地曲名的歌名闸(lyricTitleAccepted),
//     又跟本地明摆着两首歌(albumPickTitleContradicts):这样的候选只可能来自两家后备闸里只凭专辑和时长那一档;或者
//   - 冠军的歌手(WinnerArtist)按严格档、宽松档(looseArtistContains)都对不上本地歌手,却含着这一轮某个查询署名归一后的
//     写法,而那个写法只有一个字(looseContains 认、looseArtistContains 不认)。
//
// 本地曲名、专辑、歌手取 key(去掉「~durN」)。
func lyricsWinnerIdentityContradicted(key string, e enrichEntry, d *lyricsDecision) bool {
	if d == nil || d.Winner == "" || d.Winner != e.LyricsSource {
		return false
	}
	artist, title, album := splitEnrichKeyForSearch(key)
	switch {
	case d.CorrectedTitle == "":
	case d.RetryMethod == lyricQueryReasonTitleSearch && titleSearchContradicts(title, album, d.CorrectedTitle):
		return true
	case d.RetryMethod == lyricQueryReasonTitleAlbum && albumPickTitleContradicts(title, album, d.CorrectedTitle):
		return true
	}
	if d.RetryMethod == "" && d.ReusedFrom == "" && d.Path != lyricsDecisionPathSongEntityShare && (d.Winner == lyricSourceQQ || d.Winner == lyricSourceKugou) {
		if t := lyricsDecisionWinnerTitle(d); t != "" && !lyricTitleAccepted(t, title) && albumPickTitleContradicts(title, album, t) {
			return true
		}
	}
	w := d.WinnerArtist
	if w == "" || artist == "" || lyricSourceArtistMatches(w, artist) || looseArtistContains(w, artist) {
		return false
	}
	for _, q := range d.QueriesTried {
		if q.Artist != "" && looseContains(w, q.Artist) && !looseArtistContains(w, q.Artist) && !lyricSourceArtistMatches(w, q.Artist) {
			return true
		}
	}
	return false
}

// lyricsDecisionWinnerTitle:判决里冠军那个源交的歌名(第一条不是纯音乐、不是「曲库里有、没给词」标记的同源候选)。
func lyricsDecisionWinnerTitle(d *lyricsDecision) string {
	for _, c := range d.Candidates {
		if c.Source == d.Winner && !c.Instrumental && !c.TrackFoundNoLyrics {
			return c.Title
		}
	}
	return ""
}

// resetContradictedIdentityLyrics:启动迁移。冠军身份现在过不了闸的条目(lyricsWinnerIdentityContradicted)清成没解析过,交给补空
// 扫描和播放时重新自动匹配。动得了的范围同决策 441(lyricsResetEligible),清空那半段共用 resetWinnersWhere。位置在
// clearPlainTextWithoutLyrics 之后、exportLyricsFiles 之前。挂水位、只跑一次。
func resetContradictedIdentityLyrics() {
	scope := migrationScopeOf(migrationContradictedIdentity, migrationContradictedIdentityVersion).wholeLibraryOnly()
	if scope.skip() {
		return
	}
	pins := lyricsPinnedKeys() // 读文件,不能压在 enrichMu 里(见 lyricsPinnedKeys 头注)
	var list []lyricsResetPending
	enrichMu.Lock()
	for k, e := range scope.entries() {
		if lyricsResetEligible(e, pins[k]) {
			list = append(list, lyricsResetPending{k, e})
		}
	}
	enrichMu.Unlock()
	// 判据要看 key(本地曲名、歌手),resetWinnersWhere 的 verdict 拿不到它:先在这里筛,清空那半段照旧交给它(锁里再认一遍动不动得了)。
	checked := len(list)
	list = slices.DeleteFunc(list, func(p lyricsResetPending) bool {
		return !lyricsWinnerIdentityContradicted(p.key, p.e, withDecisionDetails(p.key, lyricsDecisionForCurrent(p.e)))
	})
	reset, files := resetWinnersWhere(list, pins, lyricsResetEligible, func(enrichEntry, *lyricsDecision) bool { return true })
	log.Printf("contradicted identity: checked %d entries, reset %d whose winner no longer passes the title / artist gate for a new match, removed %d lyrics files: %s",
		checked, len(reset), files, strings.Join(reset, "; "))
	scope.markDone(migrationContradictedIdentity, migrationContradictedIdentityVersion)
}
