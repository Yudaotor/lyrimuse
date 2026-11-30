package main

import "encoding/json"

// IINA 的播放列表:只在它内存里,App 读它菜单栏「播放列表」子菜单里的各项(文件名),按它此刻开着的文件的文件夹拼回完整路径,
// 只交当前这首起往后一小段(列表循环时接回开头),按认当前这首那一套换好歌名歌手,连同两项循环的勾一起交来
// (App 侧 IINAPlaylist,形状同 Pine 那份 pineQueueReply)。
// 当前这首按完整路径在里面找,找不到退回同专辑预取。单曲循环没有要预取的;它的随机是把列表本身打乱,列表顺序就是之后放的顺序,
// 不按随机推断;列表循环放到最后接回开头。见 02 章决策 316。

// iinaQueueAsk 让 App 读一次列表。单测替换它。
var iinaQueueAsk = func() (string, bool) {
	return askApp(appQueryRequest{Kind: appQueryIINAQueue}, appQueryScriptTimeout)
}

func iinaUpcoming(artist, title string, n int) ([]upcomingTrack, bool) {
	out, ok := iinaQueueAsk()
	if !ok {
		return nil, false
	}
	var q pineQueueReply
	if json.Unmarshal([]byte(out), &q) != nil || len(q.Tracks) == 0 {
		return nil, false
	}
	for i := range q.Tracks {
		q.Tracks[i].path = q.Tracks[i].File
	}
	pos := pineCurrentIndex(q.Tracks, localFileCurrentPath(artist, title), artist, title)
	if pos < 0 {
		return nil, false
	}
	if q.Repeating == "one" {
		return nil, true
	}
	return pineListUpcoming(q.Tracks, pos, n, false, q.Repeating == "all")
}
