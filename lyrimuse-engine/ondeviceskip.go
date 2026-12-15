package main

import (
	"strconv"
	"sync"
	"time"
)

// onDeviceTranslateTimeout 端上翻译每组最多等多久,到点就杀掉 helper、这组交给网络翻译。
// 引擎是后台优先级的 launchd 任务,helper 跟着按后台优先级跑,机器一忙光问一句「语言包装了没有」
// 就可能要几十秒;不单独限时的话它会吃掉整首 90 秒的额度,网络两家来不及试(见 10 章决策 29)。
var onDeviceTranslateTimeout = 10 * time.Second

// onDeviceSkipFor 端上翻译走不通(语言包没装、限时内没答复)之后,同一源语言翻成同一目标语言多久之内不再起 helper。
const onDeviceSkipFor = 30 * time.Minute

// onDeviceSkips 记着哪几组「源语言 → 目标语言」的端上翻译暂时走不通。源语言是引擎识别出来的那个(德语、土耳其语
// 各记各的,土耳其语包没装不连累德语);没识别出来、交给 helper 自己识别的组按文字系统记(onDeviceSkipSource)。
// 只在内存里,引擎重启就重新问一次。
var onDeviceSkips = &onDeviceSkipTable{until: map[onDeviceSkipKey]time.Time{}}

type onDeviceSkipKey struct {
	source string
	target string
}

// onDeviceSkipSource 是 onDeviceSkips 记的源:识别出来的语种,没有时用文字系统。
func onDeviceSkipSource(script lyricScript, source string) string {
	if source != "" {
		return translationLangBase(source)
	}
	return "script:" + strconv.Itoa(int(script))
}

type onDeviceSkipTable struct {
	mu    sync.Mutex
	until map[onDeviceSkipKey]time.Time
}

// skipping:这一组眼下要不要直接跳过端上翻译。
func (t *onDeviceSkipTable) skipping(source, target string, now time.Time) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	until, ok := t.until[onDeviceSkipKey{source, target}]
	return ok && now.Before(until)
}

// note 记一次「这一组走不通」,从 now 起 onDeviceSkipFor 之内跳过。
func (t *onDeviceSkipTable) note(source, target string, now time.Time) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.until[onDeviceSkipKey{source, target}] = now.Add(onDeviceSkipFor)
}

func (t *onDeviceSkipTable) reset() {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.until = map[onDeviceSkipKey]time.Time{}
}
