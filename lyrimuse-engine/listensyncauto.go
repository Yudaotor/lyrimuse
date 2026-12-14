package main

import "time"

// 自动同步 —— 两页「规则」段收听同步那一行下面的「自动同步」,每个方向一个开关,默认关(features.json 的
// listen_sync_auto_*_since,值是打开的那一刻)。App 每隔几分钟看一次,到点起 `sync-listens -auto`;这边拿着运行锁再判一次节流,
// 该跑才跑,每一轮的结果(含停手、中断原因)记进台账 auto[dir],App 在那一行和侧栏写原因,不弹通知。
//
// 跟手动同步的区别:
//   - 只看打开那一刻之后的收听(listenSyncAutoWindow);判重、1 小时内不碰、防回流台账都同手动。
//   - 查不清 ListenBrainz 网站有没有开着 Last.fm 导入时不跑(listenSyncBlockedServicesUnknown);手动只多写一句提示。
//   - 读不了 Last.fm 时 ListenBrainz → Last.fm 只交手动同步时勾过的来源,一组都没勾就不交(listenSyncBlockedNoSources)。
//
// Last.fm → ListenBrainz 开着时接管 iPhone 桥接里「转发完成收听」那一半(listenSyncTakesOverBridge),两条线共用排除集:同步读
// 桥接的 forwarded,桥接读同步的台账,同一首不会转两次。见 12 章决策 161。

const (
	// listenSyncAutoInterval:自动同步两轮之间至少隔多久(手动真跑也算一轮)。
	listenSyncAutoInterval = time.Hour
	// listenSyncAutoMinInterval:-interval 能调到的最短间隔(只给本机验证用)。
	listenSyncAutoMinInterval = 30 * time.Second
	// listenSyncAutoLookback:每一轮往回看多远,接住手机、网站导入晚到的收听。
	listenSyncAutoLookback = 3 * 24 * time.Hour

	// listenSyncBlockedServicesUnknown:没能确认 ListenBrainz 网站有没有开着 Last.fm 导入(令牌被拒、连不上),自动同步不跑。
	listenSyncBlockedServicesUnknown = "lb_services_unknown"
	// listenSyncBlockedNoSources:读不了 Last.fm、按来源分组时一组都没勾,自动同步不往 Last.fm 交。
	listenSyncBlockedNoSources = "no_sources"
)

// listenSyncAutoWindow:这一轮该不该跑、从哪一刻看起。距上一轮自动或手动真跑不到 interval 不跑(停手的那一轮也算)。起点是最近
// listenSyncAutoLookback;上一次把窗口看完的那一轮(lastCovered,停手、中断的不算)离得更远时(Mac 睡着、App 没开、
// 停手了几天)从那一轮再往前 listenSyncAutoLookback 看起,最远 listenSyncLookback;都不早于打开的那一刻 enabledAt。
func listenSyncAutoWindow(enabledAt, lastAuto, lastCovered, lastManual int64, now time.Time, interval time.Duration) (since int64, due bool) {
	if enabledAt <= 0 {
		return 0, false
	}
	last := max(lastAuto, lastManual)
	if last > 0 && now.Unix()-last < int64(interval/time.Second) {
		return 0, false
	}
	back := int64(listenSyncAutoLookback / time.Second)
	since = now.Unix() - back
	if lastCovered > 0 && lastCovered-back < since {
		since = lastCovered - back
	}
	since = max(since, now.Add(-listenSyncLookback).Unix(), enabledAt)
	return since, true
}

// listenSyncAutoIntervalOr:-interval 给的秒数,0 = listenSyncAutoInterval,不到 listenSyncAutoMinInterval 按它算。
func listenSyncAutoIntervalOr(secs int) time.Duration {
	if secs <= 0 {
		return listenSyncAutoInterval
	}
	return max(time.Duration(secs)*time.Second, listenSyncAutoMinInterval)
}

// listenSyncTakesOverBridge:Last.fm → ListenBrainz 的自动同步开着,桥接不再转发 iPhone 的完成收听(正在播放照旧镜像)。
func listenSyncTakesOverBridge() bool {
	return features().ListenSyncAutoLFMToLB
}
