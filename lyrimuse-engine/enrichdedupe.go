package main

import "reflect"

// shareIdenticalDecisions 让内容相同的两槽判决记录(lyrics_decision / lyrics_decision_applied)只存一份,返回合并了多少条。
//
// 引擎写入时本来就是 `e.LyricsDecisionApplied = e.LyricsDecision`(同一个指针),App 手动选词 / 标纯音乐时两槽也写成同一份,
// 编码(entryCoder)和落盘(enrichjson.go)碰到同一个指针只写一份。这里管的是两槽各写了一份的老文件:把第二槽指到第一槽再存回去。
//
// 判决记录存进缓存之后不再原地改,改它的地方都在 buildLyricsDecision 刚造出新对象、还没挂到 Applied 之前。
func shareIdenticalDecisions(m enrichMap) int {
	n := 0
	for k, e := range m.all() {
		d, a := e.LyricsDecision, e.LyricsDecisionApplied
		if d == nil || a == nil || d == a || !reflect.DeepEqual(d, a) {
			continue
		}
		e.LyricsDecisionApplied = d
		m.set(k, e)
		n++
	}
	return n
}
