package main

import "encoding/json"

// VLC 的播放列表:只在它内存里,App 经辅助功能读它主窗口那张表(App 侧 VLCPlaylist),各行按认当前这首那一套换好歌名歌手,
// 连同菜单「播放」里随机、两种循环的勾和此刻选中的那一行一起交来。行里没有文件路径。当前这首按歌名歌手在里面找,选中的那一行
// 对得上优先(换歌时它把当前这一项设成选中,用户点了别的行就对不上);找不到退回同专辑预取。单曲循环没有要预取的(它压过随机);
// 随机按 shuffleCandidates 交一批;全部循环放到最后接回开头。见 02 章决策 337。

// vlcQueueReply 是 App 交来的那份,键名跟 VLCPlaylist.QueueReply 两边一起改。
type vlcQueueReply struct {
	Repeating string           `json:"repeating"`
	Current   *int             `json:"current"`
	Tracks    []pineQueueTrack `json:"tracks"`
}

// vlcQueueAsk 让 App 读一次列表。单测替换它。
var vlcQueueAsk = func() (string, bool) {
	return askApp(appQueryRequest{Kind: appQueryVLCQueue}, appQueryScriptTimeout)
}

func vlcUpcoming(artist, title string, n int) ([]upcomingTrack, bool) {
	out, ok := vlcQueueAsk()
	if !ok {
		return nil, false
	}
	var q vlcQueueReply
	if json.Unmarshal([]byte(out), &q) != nil || len(q.Tracks) == 0 {
		return nil, false
	}
	hint := -1
	if q.Current != nil {
		hint = *q.Current
	}
	m := newQueueCurrentMatcher(artist, title)
	pos := queueCurrentIndex(len(q.Tracks), hint, func(i int) queueMatch { return m.match(q.Tracks[i].Artist, q.Tracks[i].Title) })
	if pos < 0 {
		return nil, false
	}
	if q.Repeating == "one" {
		return nil, true
	}
	return pineListUpcoming(q.Tracks, pos, n, q.Repeating == "shuffle", q.Repeating == "all")
}
