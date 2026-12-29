package main

import (
	"fmt"
	"log"
)

// 「歌词正确」:歌词管理里低可信的歌,用户听过说没错,就记下这份正文的指纹(LyricsConfirmedSHA),从「低可信」里移走。
// 不走 save_edit 的「采纳候选」:那条路按换了一份新歌词处理,会清掉出处页、署名、取回记录和手改的假名;这里只写这一个字段,
// 正文和别的字段一个都不动。也不借用 manual_pick_sha:那是「手动选定」,牵着锁定开关、同曲同步、跨专辑复用和几处补全的闸。
//
// 正文以后换了(重选、同步、手改、从备份恢复)指纹就对不上,写盘时不再写出,认可自动失效。

// lyricsConfirmErrChanged:请求里的指纹跟现在的正文对不上 —— 用户看着的那份已经被换掉了。
const lyricsConfirmErrChanged = "lyrics_changed"

// dropStaleLyricsConfirmation 清掉跟现在正文对不上的认可。正文退回在小文件里、一时读不回来时留着,不当成对不上。
func (e *enrichEntry) dropStaleLyricsConfirmation() {
	if e.LyricsConfirmedSHA == "" {
		return
	}
	lyrics, err := e.Lyrics.load()
	if err == nil && e.LyricsConfirmedSHA != manualPickFingerprint(lyrics) {
		e.LyricsConfirmedSHA = ""
	}
}

// rebindLyricsConfirmation:正文即将换成 lyrics,只是同一份的整理(解实体、换行符、删错插的空格……)。原先对得上的指纹
// 跟着换成新正文的,别让用户认可过的歌因为一次整理又回到「低可信」。在改 e.Lyrics 之前调。
func (e *enrichEntry) rebindLyricsConfirmation(lyrics string) {
	if e.LyricsConfirmedSHA != "" && e.LyricsConfirmedSHA == manualPickFingerprint(e.Lyrics.String()) {
		e.LyricsConfirmedSHA = manualPickFingerprint(lyrics)
	}
}

// applyConfirmLyrics:confirm_lyrics。Value 为真记下认可(LyricsSHA 要跟现在的正文对得上),为假去掉。
// 不记改动序号、不停在飞的那一轮:认可不影响后台重选,那一轮换了词认可自己就失效。
func applyConfirmLyrics(req enrichEditRequest) enrichEditResult {
	res := enrichEditResult{ID: req.ID}
	fail := func(code string, err error) enrichEditResult {
		res.Error, res.ErrorCode = err.Error(), code
		warnf("enrich edit: op=%s failed: %v", req.Op, err)
		return res
	}
	enrichMu.Lock()
	e, ok := enrichCache.get(req.Key)
	if !ok {
		enrichMu.Unlock()
		return fail("", fmt.Errorf("confirm_lyrics: %q is not in the cache", req.Key))
	}
	want := ""
	if req.Value {
		want = manualPickFingerprint(e.Lyrics.String())
		if want == "" || want != req.LyricsSHA {
			enrichMu.Unlock()
			return fail(lyricsConfirmErrChanged, fmt.Errorf("confirm_lyrics: %q has different lyrics now", req.Key))
		}
	}
	before := e.LyricsConfirmedSHA
	changed := before != want
	if changed {
		e.LyricsConfirmedSHA = want
		enrichCache.set(req.Key, e)
		enrichDirty = true
	}
	enrichMu.Unlock()
	if changed {
		res.Changed = 1
		if err := saveEnrichCacheChecked(); err != nil {
			if enrichNotify == nil {
				// CLI 子命令:进程一退内存里的改动就没了,同 applyEnrichEdit。
				res.Changed = 0
				return fail("", err)
			}
			warnf("enrich edit: op=%s applied, save deferred: %v", req.Op, err)
		}
	}
	res.OK = true
	log.Printf("enrich edit: op=%s value=%v changed=%d", req.Op, req.Value, res.Changed)
	return res
}
