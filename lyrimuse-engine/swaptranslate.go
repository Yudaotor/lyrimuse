package main

import (
	"context"
	"log"
	"strings"
	"time"
)

// swapTranslationTimeout 换正文之前先机翻新正文最多等多久。超时就照常换,换上之后由
// translateAfterLyricsSwapLocked 接着补。大模型这一级开着时改等 translationRoundTimeout(见 swapTranslationWait)。
var swapTranslationTimeout = 30 * time.Second

// swapTranslationWait:大模型这一级开着、账号凑齐时跟补翻译一整轮等一样久。大模型一次请求最多等 llmRequestTimeout(60 秒),
// 按 30 秒掐断的话,这次请求已经算了钱,换上正文之后补翻译又整首发一遍,花两遍钱;等得一样久,预翻译就不会比补翻译更早掐断
// 大模型。代价是换正文最多晚到 90 秒,这期间旧正文和旧译文照常显示。不跳过大模型:那样换正文时用的是用户排在后面的那一级,
// 跟用户排的顺序不符。别的翻译源都是几秒内回,仍按 30 秒。见 10 章决策 29。
func swapTranslationWait() time.Duration {
	if features().translationEngineOn(userKeyServiceLLM) {
		if _, ok := userKeyTranslateAccount(userKeyServiceLLM); ok {
			return max(swapTranslationTimeout, translationRoundTimeout)
		}
	}
	return swapTranslationTimeout
}

// swapTranslation 播放中自动换正文时预先翻好的新译文(见 prepareSwapTranslation)。零值 = 没有。
type swapTranslation struct {
	lyrics string // 这份译文对着的正文
	lrc    string
	target string
}

// prepareSwapTranslation:正在播的这首这一轮要换正文(willSwap 按锁内的条目判),现在这份带着能用的译文、
// 新胜者却没有时,先把新正文机翻好,让正文和译文同一次换上 —— 不然从换正文到机翻落地,译文是空的
// (见 10 章决策 29)。机翻关着、没在播、现在这份本来就没有能用的译文、新胜者自带能用的、新正文没有
// 要翻的行,都不翻。调用方不持有 enrichMu。翻不成返回零值,换正文照常进行。
func prepareSwapTranslation(ctx context.Context, key, artist, title string, picked *scoredLyricCandidateResult,
	willSwap func(enrichEntry) bool) swapTranslation {
	if picked == nil || picked.Lyrics == "" || !features().machineTranslationOn() {
		return swapTranslation{}
	}
	if cur := enrichPlayingKey.Load(); cur == nil || *cur != key {
		return swapTranslation{}
	}
	target := myMemoryLangCode(features().LyricsTranslationLanguage)
	if target == "" {
		return swapTranslation{}
	}
	enrichMu.Lock()
	e, ok := enrichCache[key]
	needed := ok && translationUsable(e, target) && willSwap(e)
	enrichMu.Unlock()
	if !needed {
		return swapTranslation{}
	}
	if translationUsable(enrichEntry{LyricsTr: bt(picked.LyricsTr), LyricsTrLang: picked.LyricsTrLang}, target) {
		return swapTranslation{}
	}
	if !hasTranslatableLines(picked.Lyrics, target, artist, title) {
		return swapTranslation{}
	}
	tctx, cancel := context.WithTimeout(withTranslationSwitch(ctx), swapTranslationWait())
	defer cancel()
	started := time.Now()
	res, err := machineTranslateLRC(tctx, translateClient, picked.Lyrics, target, artist, title)
	took := time.Since(started).Seconds()
	if err == nil && res.nothingToTranslate {
		return swapTranslation{}
	}
	if err != nil || res.lrc == "" {
		log.Printf("translate: %s could not translate the new lyrics before swapping them in (%.1fs), swapping without a translation", key, took)
		return swapTranslation{}
	}
	log.Printf("translate: %s translated the new lyrics before swapping them in (%d lines, engines: %s, %.1fs)",
		key, strings.Count(res.lrc, "\n")+1, res.engines, took)
	return swapTranslation{lyrics: picked.Lyrics, lrc: res.lrc, target: target}
}

// applyLocked 把预先翻好的译文挂到刚换上的正文上;正文对不上(锁外到锁内之间又被换过)、这一刻已经有能用的
// 译文、预翻期间改了译文语言或关了机翻时不挂(同 backfillTranslation 落盘前那几道核对,10 章决策 91)。写的字段跟
// backfillTranslation 翻成时一致。调用方持有 enrichMu。
func (s swapTranslation) applyLocked(e *enrichEntry) {
	if s.lrc == "" || !e.Lyrics.EqualString(s.lyrics) || translationUsable(*e, s.target) {
		return
	}
	if !features().machineTranslationOn() || myMemoryLangCode(features().LyricsTranslationLanguage) != s.target {
		return
	}
	e.keepNonMachineTranslation(s.target)
	e.LyricsTr, e.LyricsTrSource, e.LyricsTrLang = bt(s.lrc), lyricsTrSourceMachine, s.target
	e.TranslationLang = s.target
	e.TranslationTS, e.TranslationRetryCount = 0, 0
}
