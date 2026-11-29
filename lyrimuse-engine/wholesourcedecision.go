package main

import "strings"

// 排序之后读整批结果下结论的几处(挑选、重评留不留、升级、先上屏、补查轮的门槛、存档里的互证名单),同批级步骤一样只认
// 算一整家的来源当旁证(lyricProviderRegistry.wholeSource):运行时登记的来源的说法不给别的来源的候选、不给条目里别的来源
// 那份歌词作证,它的候选只代表它自己。见 09 章决策 468。

// lyricSourceStandsFor:source 的候选能不能代表 current 这个来源现存的那份歌词参加这一轮的比较 —— 算一整家的来源,或者就是
// current 自己。
func (r *lyricProviderRegistry) lyricSourceStandsFor(source, current string) bool {
	return source == current || r.wholeSource(source)
}

// archivedSourceVouches:存档(判决留痕的互证名单)里的源名算不算一整家。存档比登记表活得久:插件卸掉之后它的源名不在登记表里,
// 而没登记的名字算一整家,所以带插件前缀的要此刻登记着、又算一整家(用户声明成独立来源的)才算。
func archivedSourceVouches(source string) bool {
	reg := lyricProviders()
	if strings.HasPrefix(source, pluginSourcePrefix) && reg.descriptor(source) == nil {
		return false
	}
	return reg.wholeSource(source)
}
