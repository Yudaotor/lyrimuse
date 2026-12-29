package main

import (
	"context"
	"encoding/json"
	"log"
	"strings"
)

// 自定义歌词来源的按条目重取:存量条目补背景人声和词曲作者名单。对应内置来源的那条路在 bgbackfill.go(只认 amll /
// applemusic);这里管的是胜出源是自定义来源的条目。
//
// 清单写了 lyricsRevision 的来源,它的候选被选中时条目上记下当时取词的那一条(lyricsRefetchRecord:源名、条目原文、
// 记下时的修订号)。之后播放到这一首、而清单的修订号比记下的大(脚本交的内容变多了),或者条目还没按当前的 TTML 附属
// 内容解析器取过(lyricsBGParserVersion)时,拿记下的条目再调一次这个来源的取词,不重新搜、不重新选源、不动正文:取回来
// 的背景人声逐行核对能挂到现有主句上才写入,词曲作者名单取到就写,然后把两个标记追平,之后不再来。没取到(来源在
// 冷却、对方没答、脚本出错)不追平,同一进程里每首只试一次,下次启动后播放再试。
//
// 请求走这个来源自己的出站口:额度、令牌桶、冷却、熔断都记在它头上,按后台档算。条目上没记(来源没声明、条目太大、
// 当时是搜索结果自带的歌词)、来源已经停用或移除、清单不再声明时不重取,也不报错。见 09 章决策 494。

// pluginRefetchItemMaxBytes:条目原文超过这么多字节就不往条目上记(不重取)。
const pluginRefetchItemMaxBytes = 4096

// lyricsRefetchRecord:选中的那份歌词是哪个来源的哪一条取回来的。零值 = 没记。
type lyricsRefetchRecord struct {
	// Source:源名(plugin:<id>)。跟条目的 lyrics_source 不一样时这份记录作废。
	Source string `json:"source,omitempty"`
	// Item:当时取词的那一条,来源自己的写法(自定义来源是协议里那一条去掉 lyrics 之后的 JSON)。
	Item string `json:"item,omitempty"`
	// Revision:记下时这个来源清单的 lyricsRevision。
	Revision int `json:"revision,omitempty"`
}

// LyricsRefetcher 由能按记下的条目重取歌词的来源实现(两段式适配器)。它不是特权能力:重取的是这个来源自己交过的
// 那一条,读不到别的来源和播放器的任何东西;运行时登记的来源经 dynamicLyricSource 照转。
type LyricsRefetcher interface {
	// RefetchRevision:这个来源此刻声明的修订号,0 = 不重取。
	RefetchRevision() int
	// RefetchLyrics 拿记下的条目 item 再取一次歌词。ok 为 false 是没取到(包括条目认不出、来源没有第二段、被限流、
	// 出错),调用方当作这一次没来过。
	RefetchLyrics(ctx context.Context, q ProviderQuery, item string) (payload *LyricsPayload, ok bool)
}

// lyricsRefetcherFor:source 这个来源此刻登记着、而且能重取时交它;否则 nil。
func lyricsRefetcherFor(source string) LyricsRefetcher {
	r, _ := lyricProviders().provider(source).(LyricsRefetcher)
	if r == nil || r.RefetchRevision() <= 0 {
		return nil
	}
	return r
}

// needsLyricsRefetch:这条的歌词出自一个声明了可重取的自定义来源,记下的条目还在,而且该补一次:清单的修订号比记下的
// 大,或者条目还没按当前的 TTML 附属内容解析器取过。手改过的不动;标了纯音乐的不补;来源不在登记表里(停用、移除、
// 一个插件都没开)、清单不再声明、记录对不上现在的来源时不补。调用方持 enrichMu。
func needsLyricsRefetch(e enrichEntry) bool {
	rec := e.LyricsRefetch
	if rec.Source == "" || rec.Item == "" || rec.Source != e.LyricsSource || e.Lyrics.IsZero() || e.Instrumental || e.lyricsHandEdited() {
		return false
	}
	r := lyricsRefetcherFor(rec.Source)
	return r != nil && (rec.Revision < r.RefetchRevision() || e.LyricsBGChecked < lyricsBGParserVersion)
}

// refetchLyricsFromRecord 按条目上记的那一条重取,见文件头注。调用方已置 enrichInflight[key]。
func refetchLyricsFromRecord(key, artist, title, album string, durationSecs float64) {
	defer func() {
		enrichMu.Lock()
		delete(enrichInflight, key)
		enrichMu.Unlock()
	}()
	enrichMu.Lock()
	e, ok := enrichCache.get(key)
	needed := ok && needsLyricsRefetch(e)
	enrichMu.Unlock()
	if !needed {
		return
	}
	rec := e.LyricsRefetch
	refetcher := lyricsRefetcherFor(rec.Source)
	if refetcher == nil {
		return
	}
	revision := refetcher.RefetchRevision()
	if _, cooling := sharedLyricSourceBreaker().coolingDown(rec.Source); cooling {
		return
	}
	ctx, cancel := withCancelAfter(withBackgroundOutbound(context.Background()), bgBackfillTimeout)
	defer cancel()
	payload, ok := refetcher.RefetchLyrics(ctx, ProviderQuery{Artist: artist, Title: title, Album: album, SourceTitle: title, DurationSecs: durationSecs}, rec.Item)
	if !ok {
		log.Printf("lyrics refetch: %s  %s returned nothing", key, rec.Source)
		return
	}

	enrichMu.Lock()
	cur, ok := enrichCache.get(key)
	// 取词这段时间里正文被换了(重新选源、用户编辑),或者已经有人补过,取回来的不再对应它。
	if !ok || !cur.Lyrics.Equal(e.Lyrics) || !cur.LyricsYRC.Equal(e.LyricsYRC) || cur.LyricsSource != e.LyricsSource || cur.LyricsRefetch != rec {
		enrichMu.Unlock()
		return
	}
	switch bg := payload.Background; {
	case bg == "":
	case !backgroundAlignsWithLyrics(bg, cur.LyricsYRC.String(), cur.Lyrics.String()):
		log.Printf("lyrics refetch: %s  %s background vocals don't line up with the cached lyrics, skipped", key, rec.Source)
	default:
		cur.LyricsBG = bt(bg)
		log.Printf("lyrics refetch: %s  %s +%d background lines", key, rec.Source, strings.Count(bg, "\n"))
	}
	if len(payload.Songwriters) > 0 {
		cur.LyricsSongwriters = payload.Songwriters
		log.Printf("lyrics refetch: %s  %s %d songwriters", key, rec.Source, len(payload.Songwriters))
	}
	cur.LyricsBGChecked = lyricsBGParserVersion
	cur.LyricsRefetch.Revision = max(rec.Revision, revision)
	enrichCache.set(key, cur)
	enrichDirty = true
	// 必须先解锁:requestEnrichSaveFor 可能当场保存,保存要取 enrichMu。
	enrichMu.Unlock()
	requestEnrichSaveFor(key)
}

// pluginRefetchToken:把一条取过词的条目写成记在条目上的那一份;太大、写不出来时为空串(不记)。
func pluginRefetchToken(item TrackItem) string {
	raw := pluginItemForFetch(item)
	if len(raw) > pluginRefetchItemMaxBytes {
		return ""
	}
	var fields map[string]json.RawMessage
	if json.Unmarshal(raw, &fields) != nil || len(fields) == 0 {
		return ""
	}
	return string(raw)
}

// pluginRefetchItem:把条目上记的那一份读回成能交给取词的条目;不是协议里一条合规的条目时 ok 为 false。记下的
// 那一份带着 lyrics 的不认:要重取的是当时去取词的那一条。
func pluginRefetchItem(token string) (TrackItem, bool) {
	if token == "" || len(token) > pluginRefetchItemMaxBytes {
		return TrackItem{}, false
	}
	item, ok := (pluginLyricsDecoder{}).item(json.RawMessage(token))
	if !ok || item.Lyrics != nil {
		return TrackItem{}, false
	}
	return item, true
}
