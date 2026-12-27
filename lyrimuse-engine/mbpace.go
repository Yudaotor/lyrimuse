package main

import (
	"context"
	"errors"
	"sync"
	"time"
)

// 没人在等的 MusicBrainz 请求自己的节奏(15 章决策 209)。
//
// 有人在等的(正在放的那首、待播和同专辑预取、用户点的补搜 / 全量扫库 / 搜索、ListenBrainz 提交、榜单)只排
// musicbrainzThrottle 那 1.1 秒,被「等一下再来」挡下时当场等完重问(mbGetBody)。没人在等的(mbUnattended)另外排这里:
// 被拒不当场重问,由调用方放回队列;两次之间至少隔 mbIdleInterval,连着被拒就翻倍拉长,问成了逐级缩回。
// 在这里等的时候不占 musicbrainzThrottle 的锁,有人在等的请求照样立刻排得上。
//
// 新加整批补全:ctx 带 withBackgroundOutbound 就归这里;能一直等的再套 withMBPatient,没套的排不上就当场放弃这一次。

// mbIdleInterval:没拉长时两次之间隔多久,一小时最多约 410 次。单测置 0。
var mbIdleInterval = 8 * time.Second

const (
	// mbIdleRejectStreak:连着被拒这么多次起,每再被拒一次间隔翻一倍。MusicBrainz 平时就有三四成请求回 503,偶尔连着
	// 两次不算忙。
	mbIdleRejectStreak = 3
	// mbIdleMaxLevel:最多翻几倍(8 秒翻 5 次是 256 秒)。
	mbIdleMaxLevel = 5
	// mbIdleRecover:问成一次退回几级。
	mbIdleRecover = 2
	// mbIdleBurst:不能等的那些(歌词检索一轮只有 20 秒)最多提前用掉几次的份额;用掉的由整批补录音往后让。
	// 一位歌手的别名要问两次。
	mbIdleBurst = 4
)

type mbAttendedKey struct{}

// withMBAttended 标记这个后台档的 ctx 是有人在等的:同专辑预取、用户点出来的整批补搜。
func withMBAttended(ctx context.Context) context.Context {
	return context.WithValue(ctx, mbAttendedKey{}, true)
}

// mbUnattended:这个请求没人在等。
func mbUnattended(ctx context.Context) bool {
	attended, _ := ctx.Value(mbAttendedKey{}).(bool)
	return isBackgroundOutbound(ctx) && !attended && !isPlayerQueueTrack(ctx)
}

type mbPatientKey struct{}

// withMBPatient 标记没人在等的整批补全能一直等到轮到自己(一次几秒到几分钟)。只给单开一个 goroutine、低电量时停得下的用。
func withMBPatient(ctx context.Context) context.Context {
	return context.WithValue(ctx, mbPatientKey{}, true)
}

type mbIdlePace struct {
	now   func() time.Time
	sleep func(ctx context.Context, d time.Duration) bool

	mu sync.Mutex
	// slot:上一次用掉的份额对应的时刻,提前用时会在将来。
	slot          time.Time
	streak, level int
}

var mbIdle = &mbIdlePace{now: time.Now, sleep: sleepCtx}

// take 要一次份额。能等的(withMBPatient)等到隔够间隔、低电量模式没开;不能等的在 mbIdleBurst 之内当场给,超出就返回
// errHostGuarded。
func (p *mbIdlePace) take(ctx context.Context) error {
	patient, _ := ctx.Value(mbPatientKey{}).(bool)
	for {
		wait, ok := p.tryTake(patient)
		if ok {
			return nil
		}
		if !patient {
			return errHostGuarded
		}
		if !p.sleep(ctx, wait) || !waitLowPowerOff(ctx) {
			return ctx.Err()
		}
	}
}

func (p *mbIdlePace) tryTake(patient bool) (wait time.Duration, ok bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	now := p.now()
	next := p.slot.Add(mbIdleInterval << p.level)
	wait = next.Sub(now)
	if wait <= 0 {
		p.slot = now
		return 0, true
	}
	if !patient && wait <= (mbIdleBurst-1)*mbIdleInterval {
		p.slot = next
		return 0, true
	}
	return wait, false
}

// note 记一次应答。调用方取消的不算。
func (p *mbIdlePace) note(err error) {
	if errors.Is(err, context.Canceled) {
		return
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if err == nil || mbDefinitiveMiss(err) {
		p.streak, p.level = 0, max(0, p.level-mbIdleRecover)
		return
	}
	if p.streak++; p.streak >= mbIdleRejectStreak {
		p.level = min(p.level+1, mbIdleMaxLevel)
	}
}

// mbBackoffKey:没查成的退避记在哪个键上。没人在等的那一路没查成只挡它自己,这位歌手接着被播到时照样去查。
func mbBackoffKey(ctx context.Context, raw string) string {
	if mbUnattended(ctx) {
		return raw + "\x00idle"
	}
	return raw
}
