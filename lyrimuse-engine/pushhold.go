package main

import (
	"errors"
	"time"
)

// 推送暂停:App 的 `lyrimuse://debug/push-hold` 写的租约表(格式、每条最长 scrobbleHoldMax 同测试期带 bundle 的租约),任一租约
// 没到期,alerter.sendMessage 除「发送测试」外一律不推、返回 errPushHeld。听歌报告据此不记水位,开关关掉或到期后下一次
// 检查照常推(漏掉的那期也补上)。给真机验证用:装机、换报告来源、改渠道之类会把漏推的那期推出去的操作之前先开。见 15 章决策 163。

// pushHoldPath 由 main() 设定;为空(单测、一次性子命令)时一律当关着。
var pushHoldPath string

// errPushHeld:推送暂停开着,这条没推。不是永久失败(不挡到下一个推送时刻)。
var errPushHeld = errors.New("notify: push hold is on")

func pushHoldUntil(now time.Time) time.Time {
	// 推送暂停不按播放器分,所有租约都认、都封顶 scrobbleHoldMax。
	return holdLeasesUntil(pushHoldPath, "push hold", now,
		holdLeaseQuery{acceptAllBundles: true, globalMax: scrobbleHoldMax, scopedMax: scrobbleHoldMax})
}
