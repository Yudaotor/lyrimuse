package main

import (
	"errors"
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
// 各记各的,土耳其语包没装不连累德语);没识别出来、交给 helper 自己识别的组,缺语言包 / 模型时按 helper 报回来的源语言记
// (missingSourceOf),helper 没报、或是限时内没答复,才按文字系统记(onDeviceSkipSource)。只在内存里,引擎重启就重新问一次。
// 见 10 章决策 101。
var onDeviceSkips = &onDeviceSkipTable{until: map[onDeviceSkipKey]time.Time{}}

// missingWithSource:语言包 / 模型没装,带着 helper 认出来的源语言;errors.Is 照旧认 err(errOnDevicePackMissing、
// errBergamotModelMissing)。
type missingWithSource struct {
	err    error
	source string
}

func (e *missingWithSource) Error() string { return e.err.Error() + " (source " + e.source + ")" }
func (e *missingWithSource) Unwrap() error { return e.err }

// withMissingSource 给 err 挂上 helper 认出来的源语言;source 为空原样返回。
func withMissingSource(err error, source string) error {
	if source == "" {
		return err
	}
	return &missingWithSource{err: err, source: source}
}

// missingSourceOf 取 withMissingSource 挂上的源语言,没有返回空串。
func missingSourceOf(err error) string {
	var m *missingWithSource
	if errors.As(err, &m) {
		return m.source
	}
	return ""
}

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
