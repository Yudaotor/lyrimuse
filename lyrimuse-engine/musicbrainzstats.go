package main

import (
	"context"
	"errors"
	"log/slog"
	"sync"
	"time"
)

// 按 MusicBrainz 查歌手别名(中文名 canonicalArtistViaMusicBrainz、登记的别的写法 musicBrainzArtistAliasesChecked)没查成时
// 各处只当「没有别名」往下走,这里按窗口合成一行,答「因为没查成少了多少次别名」:
//
//	musicbrainz alias lookups asked=20 failed=3 overloaded=2 skipped=5 retried=9 recovered=6
//
// asked:真去查了几次(结果缓存命中的不算);failed:没查成的,overloaded 是其中重问完仍被「等一下再来」挡下的;
// skipped:还在退避里、没去查的;retried / recovered:所有 MusicBrainz 请求(不只别名)被「等一下再来」之后重问的次数、
// 重问成了的次数。窗口里既没有没查成的、也没有重问的就不写。

// mbAliasSummaryWindow:一行盖多久。
const mbAliasSummaryWindow = 10 * time.Minute

type mbAliasTally struct {
	first                                                  time.Time
	asked, failed, overloaded, skipped, retried, recovered int
}

var (
	mbAliasTallyMu sync.Mutex
	mbAliasTallied mbAliasTally
)

func noteMBAlias(add func(*mbAliasTally)) {
	mbAliasTallyMu.Lock()
	defer mbAliasTallyMu.Unlock()
	if mbAliasTallied.first.IsZero() {
		mbAliasTallied.first = time.Now()
	}
	add(&mbAliasTallied)
}

// noteMBAliasLookup:查了一次别名。调用方取消的不算。
func noteMBAliasLookup(err error) {
	if errors.Is(err, context.Canceled) {
		return
	}
	noteMBAlias(func(t *mbAliasTally) {
		t.asked++
		if err != nil {
			t.failed++
		}
		if mbBrieflyOverloaded(err) {
			t.overloaded++
		}
	})
}

// noteMBAliasSkipped:这位歌手还在没查成的退避里,这次没去查。
func noteMBAliasSkipped() { noteMBAlias(func(t *mbAliasTally) { t.skipped++ }) }

// noteMBOverloadRetry:被「等一下再来」之后重问了一次。
func noteMBOverloadRetry(err error) {
	noteMBAlias(func(t *mbAliasTally) {
		t.retried++
		if err == nil || mbDefinitiveMiss(err) {
			t.recovered++
		}
	})
}

// flushMBAliasSummary:窗口满了写一行;force = 不管满没满(退出前)。
func flushMBAliasSummary(now time.Time, force bool) {
	mbAliasTallyMu.Lock()
	t := mbAliasTallied
	if t.first.IsZero() || !force && now.Sub(t.first) < mbAliasSummaryWindow {
		mbAliasTallyMu.Unlock()
		return
	}
	mbAliasTallied = mbAliasTally{}
	mbAliasTallyMu.Unlock()
	if t.failed == 0 && t.skipped == 0 && t.retried == 0 {
		return
	}
	slog.Info("musicbrainz alias lookups", "asked", t.asked, "failed", t.failed, "overloaded", t.overloaded,
		"skipped", t.skipped, "retried", t.retried, "recovered", t.recovered)
}
