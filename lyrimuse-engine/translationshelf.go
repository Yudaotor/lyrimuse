package main

import (
	"hash/crc32"
	"log"
	"strings"
)

// 机翻按语言保留(10 章决策 93):当前译文语言的机翻放在 LyricsTr,别的语言的机翻收进 LyricsTrShelf,不显示、不导出;
// 切回那门语言时原样放回 LyricsTr,不再送翻。换语言那一遍只收机翻:社区译文、借来的译文、手改的译文(来源不是 machine)
// 留在原处;等机翻真要顶掉它们时,语言已知的连同来源一起收进架子(keepNonMachineTranslation),语言不详的直接顶掉。

// shelvedTranslation:收起来的一份机翻,和它翻的是哪份正文。
type shelvedTranslation struct {
	Tr string `json:"tr"`
	// LyricsCRC:翻的那份正文的 crc32(IEEE)。正文换过就对不上,这份不再用。
	LyricsCRC uint32 `json:"lyrics_crc"`
	// NotMachine:这份不是机翻(被机翻顶掉的社区、借来的、手改的译文),放回时来源还原成 Source。
	NotMachine bool   `json:"not_machine,omitempty"`
	Source     string `json:"source,omitempty"`
}

func shelfLyricsCRC(lyrics bodyText) uint32 { return crc32.ChecksumIEEE([]byte(lyrics.String())) }

// setShelf:把 lang 那份换成 s(nil = 去掉)。整份换新 map,别原地改(见 enrichEntry.LyricsTrShelf)。
func (e *enrichEntry) setShelf(lang string, s *shelvedTranslation) {
	m := make(map[string]shelvedTranslation, len(e.LyricsTrShelf)+1)
	for k, v := range e.LyricsTrShelf {
		if k != lang {
			m[k] = v
		}
	}
	if s != nil {
		m[lang] = *s
	}
	if len(m) == 0 {
		m = nil
	}
	e.LyricsTrShelf = m
}

// shelveForeignMachineTranslation:LyricsTr 是别的语言(不是 target)的机翻时收进架子、LyricsTr 清空,返回收没收。
// 语言不详的不动,交给 translationUsable 的文本判别。没有正文的只清不收(没有正文就对不上它翻的是哪份)。
func (e *enrichEntry) shelveForeignMachineTranslation(target string) bool {
	if e.LyricsTr.IsZero() || e.LyricsTrSource != lyricsTrSourceMachine || e.LyricsTrLang == "" {
		return false
	}
	lang := myMemoryLangCode(e.LyricsTrLang)
	if lang == target {
		return false
	}
	if !e.Lyrics.IsZero() {
		e.setShelf(lang, &shelvedTranslation{Tr: e.LyricsTr.String(), LyricsCRC: shelfLyricsCRC(e.Lyrics)})
	}
	e.LyricsTr, e.LyricsTrLang, e.LyricsTrSource = bodyText{}, "", ""
	// 连同这门语言的重试计数 / 节流一起清,否则新语言的第一次尝试可能被上一门语言攒下的次数挡掉
	// (needsTranslationBackfill 里 sameTarget 那段的同一个道理)。
	e.TranslationRetryCount, e.TranslationTS, e.TranslationLang = 0, 0, ""
	return true
}

// keepNonMachineTranslation:机翻要顶掉 LyricsTr 之前调。LyricsTr 不是机翻、语言已知且不是 target 时连同来源收进架子,
// 切回那门语言时原样放回(手改的译文顶掉了就找不回来)。语言不详、或标签说不是中文而正文是中文的(标签不可信,
// 同 translationUsable)不收:不知道该挂在哪门语言下。见 10 章决策 99。
func (e *enrichEntry) keepNonMachineTranslation(target string) {
	if e.LyricsTr.IsZero() || e.LyricsTrSource == lyricsTrSourceMachine || e.Lyrics.IsZero() {
		return
	}
	lang := myMemoryLangCode(e.LyricsTrLang)
	if lang == "" || lang == target {
		return
	}
	tr := e.LyricsTr.String()
	if !strings.HasPrefix(strings.ToLower(lang), "zh") && looksChinese(tr) && !containsKana(tr) {
		return
	}
	e.setShelf(lang, &shelvedTranslation{Tr: tr, LyricsCRC: shelfLyricsCRC(e.Lyrics), NotMachine: true, Source: e.LyricsTrSource})
}

// pruneShelf:去掉翻的不是现在这份正文的,返回去掉几份。
func (e *enrichEntry) pruneShelf() int {
	if len(e.LyricsTrShelf) == 0 {
		return 0
	}
	crc, has := uint32(0), !e.Lyrics.IsZero()
	if has {
		crc = shelfLyricsCRC(e.Lyrics)
	}
	n := 0
	for lang, s := range e.LyricsTrShelf {
		if !has || s.Tr == "" || s.LyricsCRC != crc {
			e.setShelf(lang, nil)
			n++
		}
	}
	return n
}

// restoreShelvedTranslation:架子上 target 那份翻的就是现在这份正文时放回 LyricsTr(顶掉原来的,调用方先判该不该顶),
// 返回放没放回。target 那份不管放没放回都从架子上拿掉:对不上正文的就是没用了。
func (e *enrichEntry) restoreShelvedTranslation(target string) bool {
	s, ok := e.LyricsTrShelf[target]
	if !ok {
		return false
	}
	e.setShelf(target, nil)
	if e.Lyrics.IsZero() || s.Tr == "" || shelfLyricsCRC(e.Lyrics) != s.LyricsCRC {
		return false
	}
	e.keepNonMachineTranslation(target)
	source := lyricsTrSourceMachine
	if s.NotMachine {
		source = s.Source
	}
	e.LyricsTr, e.LyricsTrSource, e.LyricsTrLang = bt(s.Tr), source, target
	e.TranslationLang, e.TranslationTS, e.TranslationRetryCount = target, 0, 0
	return true
}

// restoreShelvedTranslationLocked:机翻回填那一路先看架子,有这门语言、翻的就是这份正文的就直接放回,不送翻。
// 返回放没放回。调用方持 enrichMu。
func restoreShelvedTranslationLocked(key, target string) bool {
	e, ok := enrichCache.get(key)
	if !ok || target == "" || len(e.LyricsTrShelf) == 0 || translationUsable(e, target) {
		return false
	}
	if _, has := e.LyricsTrShelf[target]; !has {
		return false
	}
	restored := e.restoreShelvedTranslation(target)
	enrichCache.set(key, e)
	enrichDirty = true
	if restored {
		log.Printf("translate: %s restored its kept %s translation", key, target)
	}
	return restored
}

// shelveStaleTranslations 把语言跟当前设置对不上的**机翻**收进架子(不显示、不导出),架子上有当前语言、
// LyricsTr 空着的放回来;架子上翻的不是现在这份正文的丢掉。
//
// 只靠 needsTranslationBackfill 不够:那道判断只在播放到这首歌、或它排在待播队列里时才跑(见 translatestart.go),
// 改了语言之后以前听过的歌会一直显示旧语言的机翻(机翻开关关着时一直显示),导出文件也是旧语言。
//
// 两个触发点:启动时扫一遍(main.go 的启动步骤,也是老缓存的迁移:LyricsTr 里别的语言的机翻按 lyrics_tr_lang 收进架子);
// 运行中改了译文语言,maybeReloadFeatures 热重读发现语言变了就调 reapplyTranslationLanguage。
//
// 只碰 lyrics_tr_source == "machine" 的。社区译文、借来的、手改的留在原处,语言对不上时照旧由 translationUsable
// 判不可用、让机翻(或架子上那份)在回填时顶上。
//
// 调用点必须夹在 importLyricsFromFiles() 和 exportLyricsFiles() 之间:前者让磁盘上的 lyrics/ 文件赢,后者把这里
// 换掉的译文同步成重写或删掉对应的 .tr.lrc。顺序错了,收起的译文会在下次启动被 import 原样导回来。
//
// 返回 LyricsTr 变了的 key:运行中那条路要按条重写导出文件(启动时由后面整份导出负责)。
func shelveStaleTranslations() []string {
	target := myMemoryLangCode(features().LyricsTranslationLanguage)
	if target == "" {
		return nil
	}
	enrichMu.Lock()
	var changedKeys []string
	shelved, restored, pruned := 0, 0, 0
	for key, e := range enrichCache.all() {
		if e.LyricsTr.IsZero() && len(e.LyricsTrShelf) == 0 {
			continue
		}
		trChanged := e.shelveForeignMachineTranslation(target)
		if trChanged {
			shelved++
		}
		n := e.pruneShelf()
		pruned += n
		if e.LyricsTr.IsZero() && e.restoreShelvedTranslation(target) {
			restored++
			trChanged = true
		}
		if trChanged || n > 0 {
			enrichCache.set(key, e)
		}
		if trChanged {
			changedKeys = append(changedKeys, key)
		}
	}
	dirty := shelved+restored+pruned > 0
	if dirty {
		// 必须置脏:saveEnrichCache 开头就是 `if !enrichDirty || enrichPath == "" { return }`,
		// 不置的话下面那次保存会被静默跳过,改动只活在内存里、重启就回来了。
		enrichDirty = true
	}
	enrichMu.Unlock()
	if dirty {
		log.Printf("translations for %q: kept %d machine translation(s) of other languages aside, put back %d, dropped %d outdated", target, shelved, restored, pruned)
		// 必须在解锁之后:saveEnrichCache 自己要拿同一把 enrichMu。
		saveEnrichCache()
	}
	return changedKeys
}

// reapplyTranslationLanguage:运行中改了译文语言时,收起旧语言的机翻、放回新语言那份,并按条重写这几首的导出文件
// (译文清空 = 删掉 .tr.lrc,见 lyricsexport.go)。由 maybeReloadFeatures 在后台 goroutine 里调。
func reapplyTranslationLanguage() {
	if keys := shelveStaleTranslations(); len(keys) > 0 {
		exportLyricsFilesFor(keys...)
	}
}
