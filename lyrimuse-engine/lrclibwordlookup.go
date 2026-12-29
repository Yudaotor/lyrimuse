package main

import (
	"context"
	"log"
	"slices"
	"time"
)

// LRCLIB 逐行歌词在后台补一次逐字。
//
// LRCLIB 上同一份歌词常有好几条,只有其中一条带逐字。精确查询(/api/get)交回哪一条由服务端定,拿到时间轴、时长对得上的就收工
// (resolveLRCLIBLyric),不会为了逐字再搜索一次。这里补上:选定的歌词就是 LRCLIB 的逐行、同一轮里别家也没给出能用的逐字时,
// 歌词照常显示,在后台搜一次(正在放的首次解析一完就搜,早就解析好的播放到时搜),过了身份和时长各道门的条目里有同一份歌词(lrclibWordTimedTwin:正文和时间轴都对得上)
// 又带逐字的,就换上那一条。译文和罗马音按行搬到新的时间戳上。
//
// 一份正文只搜一次:搜过没有、或者不用搜(这份本来就是搜索里挑的、那时没找到带逐字的,或别家有逐字)记进 LyricsWordLookup。没问成的不记,过
// lrclibWordLookupRetry 再播到才重来。用户选定、手改、校准过的不动,关掉「随匹配算法更新重新选择」的也不动。见 09 章决策 535。

// lrclibWordLookupTimeout:排队加搜索一共给多久。
const lrclibWordLookupTimeout = 30 * time.Second

// lrclibWordLookupRetry:没问成(过载、连不上)之后隔多久才为同一首再搜。
const lrclibWordLookupRetry = 30 * time.Minute

// lrclibWordLookupTried:这一进程里每个 key 最近一次开搜的时刻。调用方持 enrichMu。
var lrclibWordLookupTried = map[string]time.Time{}

// lrclibWordLookupFingerprint:LyricsWordLookup 记的值,正文换了就对不上,新的那份再搜一次。
func lrclibWordLookupFingerprint(lyrics string) string { return lyricsBodyFingerprint(lyrics, "") }

// lrclibLineLyrics:歌词是 LRCLIB 的逐行、没有逐字。
func lrclibLineLyrics(e enrichEntry) bool {
	return e.LyricsSource == lyricSourceLRCLIB && !e.Lyrics.IsZero() && e.LyricsYRC.IsZero() && !e.Instrumental
}

// lyricsUserTouched:歌词、来源、假名或罗马音里有一样是用户自己定的。
func lyricsUserTouched(e enrichEntry) bool {
	return e.ManualLyrics || e.ManualPickSHA != "" || e.LyricsSourceChoice != "" || e.LyricsKanaUser != "" || e.LyricsRomaUser != "" ||
		e.LyricsRomaExportRules == exportRomaPinned
}

// needsLRCLIBWordLookup:该不该为这条搜一次。pinned:用户校准过它的时间轴(lyricsCalibratedLocked)。时长不知道时没法核对是不是同一版,
// 不搜。
func needsLRCLIBWordLookup(e enrichEntry, durationSecs float64, pinned, autoUpgrade bool) bool {
	return lrclibLineLyrics(e) && durationSecs > 0 && autoUpgrade && !pinned && !lyricsUserTouched(e) && lyricSourceEnabled(lyricSourceLRCLIB) &&
		e.LyricsWordLookup != lrclibWordLookupFingerprint(e.Lyrics.String())
}

// lrclibWordLookupStart:现在就能搜时记下时刻、返回 true。LRCLIB 在熔断冷却、后台请求因限流暂停、离上一次开搜不到
// lrclibWordLookupRetry 时返回 false,不算搜过。调用方持 enrichMu。
func lrclibWordLookupStart(key string, now time.Time) bool {
	if last, ok := lrclibWordLookupTried[key]; ok && now.Sub(last) < lrclibWordLookupRetry {
		return false
	}
	if _, cooling := sharedLyricSourceBreaker().coolingDown(lyricSourceLRCLIB); cooling {
		return false
	}
	if _, paused := sharedHostGuard().backgroundPausedUntil(lrclibHost); paused {
		return false
	}
	lrclibWordLookupTried[key] = now
	return true
}

// startLRCLIBWordLookupIfPlaying:首次解析刚查完、放的还是这一首时接着搜。播放中的下一次分派要等到发「正在播放」那一刻(最长一分钟),
// 等不到就只能下次播放再补。预取的歌留到播放时再搜。调用方不持 enrichMu,已经放开 enrichInflight[key]。
func startLRCLIBWordLookupIfPlaying(key, artist, title, album string, durationSecs float64) {
	pins, pinContent := lyricsPinSnapshot() // 读文件,拿 enrichMu 之前取
	enrichMu.Lock()
	defer enrichMu.Unlock()
	e, ok := enrichCache.get(key)
	if cur := enrichPlayingKey.Load(); !ok || cur == nil || *cur != key || enrichInflight[key] ||
		!needsLRCLIBWordLookup(e, durationSecs, lyricsCalibratedLocked(key, pins, pinContent), features().LyricsAutoUpgrade) ||
		!lrclibWordLookupStart(key, time.Now()) {
		return
	}
	enrichInflight[key] = true
	go lookUpLRCLIBWordTiming(context.Background(), key, artist, title, album, durationSecs)
}

// settleLRCLIBWordLookup:一轮写完正文之后,别家这一轮有能用的逐字而选定的仍是 LRCLIB 的逐行,记成不用搜。
func (e *enrichEntry) settleLRCLIBWordLookup(scored []scoredLyricCandidateResult) {
	if lrclibLineLyrics(*e) && slices.ContainsFunc(scored, func(c scoredLyricCandidateResult) bool {
		return c.Source != lyricSourceLRCLIB && c.Score >= 0 && c.HasWordTiming
	}) {
		e.LyricsWordLookup = lrclibWordLookupFingerprint(e.Lyrics.String())
	}
}

// lrclibFindWordTimedCopy:搜一次(一个请求),找跟 lyrics 是同一份歌词、带逐字的那条。三栏传没归一化的写法:LRCLIB 按原样收录的多,
// 日文汉字转成简体就搜不到。answered:有了结论(含没有);没问成时为 false。这一进程里取过这首、而且那份就是从搜索里挑的、
// 不带逐字,就是找过没有,不发请求;挑出来的带逐字而条目还是逐行(条目存在先、之后重评没换上),照常搜。
func lrclibFindWordTimedCopy(ctx context.Context, artist, title, album string, durationSecs float64, lyrics string) (r lrclibResult, found, answered bool) {
	qa, qt, qal := searchQueryFields(artist, title, album)
	key := lrclibCacheKey(qa, qt, qal, durationSecs)
	artist, title, album = composeNFC(artist), composeNFC(title), composeNFC(album)
	lrclibMu.Lock()
	known, ok := lrclibCache.get(key)
	lrclibMu.Unlock()
	ok = ok && sameAskedDuration(known.asked, durationSecs)
	if ok && known.r.searched && known.r.yrc == "" {
		return lrclibResult{}, false, true
	}
	ctx, sub := withLyricSubFetch(ctx)
	items := lrclibSearchCandidatesBy(ctx, searchTitleVariants(title)[:1], artist, title, album, durationSecs, 10*time.Second)
	var passed []*lrclibSearchItem
	for i := range items {
		if it := &items[i]; isTimedLRC(it.SyncedLyrics) && lrclibItemIsSong(it, artist, title, album, durationSecs) {
			passed = append(passed, it)
		}
	}
	twin := lrclibWordTimedTwin(&lrclibSearchItem{SyncedLyrics: lyrics}, passed, durationSecs)
	if twin == nil {
		return lrclibResult{}, false, sub.complete(ctx)
	}
	r = lrclibTimedResult(*twin)
	if ok {
		// 同一进程里之后的重评、重新匹配拿到的也是带逐字的这份。
		lrclibMu.Lock()
		lrclibCache.put(key, lrclibCached{r: r, asked: known.asked, form: known.form})
		lrclibMu.Unlock()
	}
	return r, true, true
}

// lookUpLRCLIBWordTiming 搜一次、找到就换上,见文件头注。base 带着用户存的检索曲名(withLyricSearchTitle)。调用方已置
// enrichInflight[key]。
func lookUpLRCLIBWordTiming(base context.Context, key, artist, title, album string, durationSecs float64) {
	defer func() {
		enrichMu.Lock()
		delete(enrichInflight, key)
		enrichMu.Unlock()
	}()
	enrichMu.Lock()
	e, ok := enrichCache.get(key)
	stamp := enrichEditStampLocked()
	enrichMu.Unlock()
	if !ok || !lrclibLineLyrics(e) {
		return
	}
	ctx, cancel := withCancelAfter(withBackgroundOutbound(base), lrclibWordLookupTimeout)
	defer cancel()
	searchTitle := lyricSearchTitleOrStored(ctx, e.LyricsSearchTitle, title)
	r, found, answered := lrclibFindWordTimedCopy(ctx, artist, searchTitle, album, durationSecs, e.Lyrics.String())
	if !answered {
		log.Printf("lrclib word lookup: %s  search not answered, asking again later", key)
		return
	}
	var c *scoredLyricCandidateResult
	if found {
		c = lrclibWordTimedCandidate(artist, searchTitle, album, durationSecs, r)
	}
	var roma string
	if c != nil {
		roma = lrclibWordSwapRoma(e, *c)
	}
	pins, pinContent := lyricsPinSnapshot() // 读文件,拿 enrichMu 之前取

	enrichMu.Lock()
	cur, ok := enrichCache.get(key)
	// 搜的这段时间里正文被换了,或者用户改过、校准过这首:结论不再对应它。
	if !ok || !lrclibLineLyrics(cur) || !cur.Lyrics.Equal(e.Lyrics) || lyricsUserTouched(cur) || enrichEditedSinceLocked(key, stamp) ||
		lyricsCalibratedLocked(key, pins, pinContent) {
		enrichMu.Unlock()
		return
	}
	if c == nil {
		cur.LyricsWordLookup = lrclibWordLookupFingerprint(cur.Lyrics.String())
		enrichCache.set(key, cur)
		enrichDirty = true
		enrichMu.Unlock()
		log.Printf("lrclib word lookup: %s  no word-timed copy of these lyrics", key)
		requestEnrichBookkeepingSave(key)
		return
	}
	leadsGroup := !songShareFollower(cur)
	cur.swapInLRCLIBWordTiming(*c, roma)
	enrichCache.set(key, cur)
	enrichDirty = true
	translateAfterLyricsSwapLocked(key)
	// 必须先解锁:落盘、导出都要取 enrichMu。
	enrichMu.Unlock()
	log.Printf("lrclib word lookup: %s  swapped in the word-timed copy", key)
	commitEnrichSave(key)
	exportLyricsFilesFor(key)
	if leadsGroup {
		shareFollowAfterSwap(key)
	}
	if enrichNotify != nil {
		select {
		case enrichNotify <- struct{}{}:
		default:
		}
	}
}

// lrclibWordTimedCandidate 把搜到的那条按正常解析同一套装成候选(实体还原、括号里的背景人声、时间轴重挂),装完没有能用的逐字、
// 或者被判不能用时为 nil。
func lrclibWordTimedCandidate(artist, title, album string, durationSecs float64, r lrclibResult) *scoredLyricCandidateResult {
	artist, title, album = searchQueryFields(artist, title, album)
	src := r.sourceResult()
	src.source = lyricSourceLRCLIB
	scored := rankLyricSourceResults(artist, title, album, durationSecs, map[string]lyricSourceResult{lyricSourceLRCLIB: src})
	for i := range scored {
		if c := &scored[i]; c.Source == lyricSourceLRCLIB && c.Score >= 0 && c.HasWordTiming && c.LyricsYRC != "" {
			return c
		}
	}
	return nil
}

// lrclibWordSwapRoma:换上 c 之后用的罗马音:现有那份按行搬过去,搬不成用 c 自带的,都没有再生成。要起子进程,别持 enrichMu 调。
func lrclibWordSwapRoma(e enrichEntry, c scoredLyricCandidateResult) string {
	if moved, ok := borrowedRoma(c.Lyrics, e.Lyrics.String(), e.LyricsRoma.String()); ok {
		return moved
	}
	return generatedRomaFor(c.Lyrics, c.LyricsRoma, e.SongLanguage, nextLyricsKana(e.LyricsKana, c.Lyrics, c.LyricsYRC, nil))
}

// swapInLRCLIBWordTiming 换上同一份歌词带逐字的那条。来源、语种、选词时的曲长、打分版本都没变;分数加上逐字那一项。译文按行搬到新的
// 时间戳上,搬不成就清掉、由补翻译那条路重来。
func (e *enrichEntry) swapInLRCLIBWordTiming(c scoredLyricCandidateResult, roma string) {
	if !e.LyricsTr.IsZero() {
		moved, ok := borrowedTranslation(c.Lyrics, e.Lyrics.String(), e.LyricsTr.String())
		e.LyricsTr = bt(moved)
		if !ok {
			e.LyricsTr, e.LyricsTrLang, e.LyricsTrSource = bodyText{}, "", ""
			e.resetTranslationAttempts()
		}
	}
	e.LyricsKana = nextLyricsKana(e.LyricsKana, c.Lyrics, c.LyricsYRC, nil)
	e.Lyrics, e.LyricsYRC, e.LyricsRoma = bt(c.Lyrics), bt(c.LyricsYRC), bt(roma)
	e.LyricsBG, e.LyricsBGChecked = bt(c.LyricsBG), lyricsBGParserVersion
	e.dropHokkienRoma()
	e.dropUnusableCantoneseRoma()
	e.LyricsScore += wordTimingPoints
	e.LyricsWordLookup = ""
}
