package main

import (
	"context"
	"log"
	"slices"
	"strings"
	"time"
)

// 机器转写(machinelyrics.go)没有别家带时间轴的正文互证时,还认一份人工词替它作证,认的就是词对:时间轴用机器转写自己的
// (它本来就是照这条录音转写的),作证的那份只比对,不显示、不加分。两种来源:
//   - 这一轮别的源给这首歌的纯文本,含 ownPlain(vouchMachineTranscripts,每轮重算);
//   - LRCLIB 上同名歌、别的歌手的词(witnessMachineTranscripts,只在一条能用的都没有、只剩机器转写时查一次)。翻唱、DJ 版
//     唱的是同一份词,录音不是同一条,所以那边的时间轴一律不用。
// 有没有对上用正文互证那一套:lyricConsensusBody 的 3-gram、lyricConsensusSimThreshold。纯音乐被胡写的词跟同名歌的词重合
// 不到 0.15,真唱的在 0.7 以上。
//
// 怎么保证作证的是另一来源的人工词:自己带机器标记的不算;天琴转写就是经它们流出来的那几家(描述符的 MachineTranscripts)交的
// 纯文本不算;LRCLIB 谁都能上传,本轮那份跟转写一字不差的当同一份的副本,按歌名找的只认别的歌手的(转写只跟着这条录音走,
// 别的歌手名下的不会是它的副本),时间轴整份相同的也不算。
//
// 只看词对不对得上不够:器乐翻奏上的机器转写常常就是原唱的词(小号版《Hallelujah》、吉他版《Days of Wine and Roses》),跟
// 原唱那份逐字相同,别的源给这条录音挂的纯文本也是。所以这一轮只要有一家说这首是纯音乐、没有人声(noVocals),或者曲库里有
// 这首、没有歌词,两种都不认;按歌名找还要求会说这种话的几家这一轮都答了(machineDeniersAnswered)、LRCLIB 把这首本身问成了
// (lrclibAnswered):常常只有一家说得出来,它没答上就等下一轮。见 09 章决策 531。

// vouchMachineTranscripts:批级步骤,给候选里的机器转写填 machineWitness。两条流水线(rankLyricSourceResultsWith、
// mergeLyricCandidateRounds)都要在打分之前调。denied:这一轮有源说这首是纯音乐,或者有歌没词。
func vouchMachineTranscripts(reg *lyricProviderRegistry, candidates []lyricCandidate, denied bool) {
	for i := range candidates {
		c := &candidates[i]
		if denied || c.saidNoVocals {
			c.machineWitness, c.machineUnvouched = "", false
			continue
		}
		if !c.machineGenerated || c.machineWitness != "" {
			continue
		}
		own := lyricConsensusBody(c.lyrics)
		for _, w := range candidates {
			if w.source == c.source || !reg.wholeSource(w.source) || reg.sourceCarriesMachineTranscripts(w.source) {
				continue
			}
			text := w.ownPlain.lyrics
			if w.plainTextOnly {
				text = w.lyrics
			}
			if text == "" || w.machineGenerated || lyricMachineGenerated(text) || plainTextWithoutLyrics(text, w.title) {
				continue
			}
			body := lyricConsensusBody(text)
			if w.source == lyricSourceLRCLIB && body == own {
				continue
			}
			if lyricBodySimilarity(own, body) >= lyricConsensusSimThreshold {
				c.machineWitness = w.source
				break
			}
		}
	}
}

// markSaidNoVocals:这一轮有源的曲目信息说这首没有人声(lyricSourceResult.noVocals)时,给机器转写都记上。只当兜底的那个源不算
// (描述符带 instrumentalFallbackNoVocals 的汽水:它把没录词的有人声歌也标成没有人声,09 章决策 423)。
func markSaidNoVocals(reg *lyricProviderRegistry, candidates []lyricCandidate, raw map[string]lyricSourceResult) {
	said := slices.ContainsFunc(reg.networkNames, func(s string) bool {
		d := reg.descriptor(s)
		return raw[s].noVocals && !(d.Assembly != nil && d.Assembly.Instrumental.has(instrumentalFallbackNoVocals))
	})
	for i := range candidates {
		candidates[i].saidNoVocals = said && candidates[i].machineGenerated
	}
}

// lyricBodySimilarity:两份 lyricConsensusBody 的 3-gram 重合度;有一份短到不够比(lyricConsensusMinBodyRunes)时是 0。
func lyricBodySimilarity(a, b string) float64 {
	if len([]rune(a)) < lyricConsensusMinBodyRunes || len([]rune(b)) < lyricConsensusMinBodyRunes {
		return 0
	}
	return gramJaccard(lyricGram3Set(a), lyricGram3Set(b))
}

// lyricRejectedAsMachine:这条是没人作证、判了废的机器转写。
func lyricRejectedAsMachine(r scoredLyricCandidateResult) bool {
	return r.Score < 0 && r.Lyrics != "" && r.hasScoreTerm(scoreRejectMachineGenerated)
}

const machineWitnessTimeout = 5 * time.Second

// witnessMachineTranscripts:results 里能用的一条都没有、又有判了废的机器转写时,拿 LRCLIB 上同名歌的人工词核对;对得上的
// 记下作证的是谁、整批重新打分;一份都对不上时看能不能不靠印证放行(releaseUnvouchedTranscripts)。最多 2 个请求:按歌名搜一次,一条同名的都没有、歌名又有繁体写法时再按繁体搜一次。
// 没开 LRCLIB、这一轮限定了不问它、反证还没收齐时不查。
func witnessMachineTranscripts(ctx context.Context, artist, title, album string, durationSecs float64, results []scoredLyricCandidateResult) []scoredLyricCandidateResult {
	usable := lyricCandidateUsable(results)
	pending := false
	for _, r := range results {
		if usable(r) || r.Instrumental || r.TrackFoundNoLyrics || r.saidNoVocals {
			return results
		}
		pending = pending || lyricRejectedAsMachine(r)
	}
	if !pending || localIsInstrumentalVersion(title, album) || !lrclibAskable(ctx) || !machineDeniersAnswered(ctx) ||
		!lrclibAnswered(artist, lyricSourceTitleFor(ctx, title), album, durationSecs) {
		return results
	}
	bare := strings.TrimSpace(stripParens(dashVersionTailAsBracket(title)))
	if bare == "" {
		bare = title
	}
	items := lrclibItemsNamed(ctx, bare, artist)
	if len(items) == 0 {
		if alt := guessTraditionalTitle(bare); alt != bare && !containsKana(title) && !containsHangul(title) {
			items = lrclibItemsNamed(ctx, alt, artist)
		}
	}
	vouched := false
	for i := range results {
		r := &results[i]
		if !lyricRejectedAsMachine(*r) {
			continue
		}
		if w, sim := lrclibMachineWitness(*r, items); w != nil {
			r.witnessedByName = lyricSourceLRCLIB + ":" + w.ArtistName
			vouched = true
			log.Printf("lyrics: machine transcript from %s for %q - %q matches lrclib lyrics by %q (%.2f), keeping it", r.Source, artist, title, w.ArtistName, sim)
		}
	}
	if !vouched && !releaseUnvouchedTranscripts(ctx, artist, title, album, durationSecs, results) {
		return results
	}
	return mergeLyricCandidateRounds(artist, title, album, durationSecs, results, nil)
}

// lrclibAskable:LRCLIB 开着,这一轮也没限定不问它。
func lrclibAskable(ctx context.Context) bool {
	only := lyricSourceOnlyFrom(ctx)
	return lyricSourceEnabled(lyricSourceLRCLIB) && (only == nil || only[lyricSourceLRCLIB])
}

// machineDeniersAnswered:开着的源里,会说「纯音乐」「没有歌词」的那几家(描述符的 Assembly.Instrumental 不为空)这一轮都答了:
// 没有一直连不上、在熔断冷却、被跳过、被总截止掐掉、有请求没问成的。
func machineDeniersAnswered(ctx context.Context) bool {
	reg, breaker := lyricProviders(), sharedLyricSourceBreaker()
	unreachable := breaker.transportFailureCodes()
	skipped := lyricSourceRoundFrom(ctx).skippedSources()
	return !slices.ContainsFunc(enabledNetworkLyricSources(), func(s string) bool {
		d := reg.descriptor(s)
		if d == nil || d.Assembly == nil || d.Assembly.Instrumental == 0 {
			return false
		}
		_, cooling := breaker.coolingDown(s)
		return cooling || unreachable[s] != "" || slices.Contains(skipped, s) || lyricDeadlineMissed(ctx, s) ||
			lyricSourceUnanswered(ctx, s)
	})
}

// lrclibItemsNamed:LRCLIB 上按歌名搜到、歌名对得上、带词、不是 artist 唱的那几条。
func lrclibItemsNamed(ctx context.Context, title, artist string) []lrclibSearchItem {
	var out []lrclibSearchItem
	for _, it := range lrclibSearchItems(ctx, "", title, machineWitnessTimeout) {
		if it.Instrumental || !lyricTitleAccepted(it.TrackName, title) || lyricSourceArtistMatches(it.ArtistName, artist) ||
			(it.PlainLyrics == "" && !isTimedLRC(it.SyncedLyrics)) {
			continue
		}
		out = append(out, it)
	}
	return out
}

// lrclibMachineWitness:items 里跟机器转写 r 的正文最像、过了门槛的人工词,没有时 w 为 nil。
func lrclibMachineWitness(r scoredLyricCandidateResult, items []lrclibSearchItem) (w *lrclibSearchItem, sim float64) {
	own := lyricConsensusBody(r.Lyrics)
	timeline := displayedTimeline(r.Lyrics, r.LyricsYRC)
	for i := range items {
		it := &items[i]
		text := it.PlainLyrics
		if isTimedLRC(it.SyncedLyrics) {
			text = it.SyncedLyrics
		}
		if lyricMachineGenerated(text) || lyricMachineGenerated(it.PlainLyrics) || strings.Contains(it.Lyricsfile, machineLyricsCredit) {
			continue
		}
		s := lyricBodySimilarity(own, lyricConsensusBody(text))
		if s < lyricConsensusSimThreshold || s <= sim || timelinesIdentical(timeline, displayedTimeline(text, "")) {
			continue
		}
		w, sim = it, s
	}
	return w, sim
}
