package main

import (
	"context"
	"testing"
	"testing/synctest"
	"time"
)

// 一次调用里有 host/fetch 被这个来源自己的冷却挡下(-32805),脚本以没接住的异常收场(SCRIPT_ERROR):按被限流记,带着
// 「是自己的闸挡下的」和还要等多久。脚本自己用 ctx.error 抛的代码照它说的记;结果形状不对、不认识的代码、别的协议
// 错误照旧算后端出错。没被挡下过的调用里,没接住的异常照旧算后端出错:记录按调用分,同一个任务的别的调用被挡下过不算。
func TestPluginRPCUncaughtErrorAfterThrottledFetch(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := newRPCPeer(t)
		m := rpcTestManifest(t, nil)
		gate := newPluginLocalFetchGate(m.Limits)
		c := p.startClient(m, pluginHostServices{Gate: gate}, pluginEngineLimits{MaxResultBytes: 200}, nil)
		task := c.beginTask(time.Now().Add(30*time.Second), false)
		gate.Cooldown(time.Now(), 2500*time.Millisecond)
		fetch := func(request map[string]any) map[string]any {
			return p.ask("host/fetch", map[string]any{"call": rpcCallID(request), "request": map[string]any{"url": "https://lyrics.example/search"}})
		}
		for name, tc := range map[string]struct {
			held   bool
			answer func(request map[string]any)
			want   StageError
		}{
			"没接住的异常": {true, func(r map[string]any) { p.fail(r, rpcPluginError, map[string]any{"code": "SCRIPT_ERROR"}) },
				StageError{Status: taskRateLimited, RetryAfterSecs: 3, Throttled: true}},
			"脚本自己抛 UNAVAILABLE": {true, func(r map[string]any) { p.fail(r, rpcPluginError, map[string]any{"code": "UNAVAILABLE"}) }, StageError{Status: taskUnavailable}},
			"脚本自己抛 SKIPPED":     {true, func(r map[string]any) { p.fail(r, rpcPluginError, map[string]any{"code": "SKIPPED"}) }, StageError{Status: taskSkipped}},
			"脚本自己抛 RATE_LIMITED": {true, func(r map[string]any) {
				p.fail(r, rpcPluginError, map[string]any{"code": "RATE_LIMITED", "retryAfter": 9})
			}, StageError{Status: taskRateLimited, RetryAfterSecs: 9}},
			"结果形状不对":      {true, func(r map[string]any) { p.fail(r, rpcPluginError, map[string]any{"code": "BAD_RESULT"}) }, StageError{Status: taskPluginError}},
			"不认识的插件错误码":   {true, func(r map[string]any) { p.fail(r, rpcPluginError, map[string]any{"code": "QUOTA_EXHAUSTED"}) }, StageError{Status: taskPluginError}},
			"-32000 没带代码": {true, func(r map[string]any) { p.fail(r, rpcPluginError, nil) }, StageError{Status: taskPluginError}},
			"执行时间超限":      {true, func(r map[string]any) { p.fail(r, rpcResourceExhausted, map[string]any{"limit": "jsTime"}) }, StageError{Status: taskPluginError}},
			"带别的码却写着 SCRIPT_ERROR": {true, func(r map[string]any) {
				p.fail(r, rpcInternalError, map[string]any{"code": "SCRIPT_ERROR"})
			}, StageError{Status: taskPluginError}},
			"过了截止":         {true, func(r map[string]any) { p.fail(r, rpcDeadlineExceeded, nil) }, StageError{Status: taskTimeout}},
			"这次调用没被挡下过的异常": {false, func(r map[string]any) { p.fail(r, rpcPluginError, map[string]any{"code": "SCRIPT_ERROR"}) }, StageError{Status: taskPluginError}},
		} {
			done, request := p.searchAsync(c, context.Background(), task, twoStageTrack{})
			if tc.held {
				code, data := rpcErrorOf(fetch(request))
				if code != rpcThrottled || data["reason"] != pluginThrottleCooldown {
					t.Fatalf("%s:冷却里的 host/fetch 该回 -32805 cooldown,得到 %d %v", name, code, data)
				}
			}
			tc.answer(request)
			fault := <-done
			if fault == nil || fault.Status != tc.want.Status || fault.RetryAfterSecs != tc.want.RetryAfterSecs || fault.Throttled != tc.want.Throttled {
				t.Errorf("%s:得到 %+v,期望 %+v", name, fault, tc.want)
			}
		}
		// 被挡下的请求记进任务的上游请求记录:没发出去,带着还要等多久(毫秒进位成秒)。
		answers := task.answers()
		if len(answers) != 10 {
			t.Fatalf("十次调用各有一个被挡下的请求,记了 %d 个", len(answers))
		}
		for i, a := range answers {
			if a != (UpstreamAnswer{Throttled: true, RetryAfterSecs: 3}) {
				t.Errorf("第 %d 个上游请求记成 %+v", i+1, a)
			}
		}
		// 一次调用里先被挡下、后面又有请求发成了:没接住的异常仍按被限流记,等多久取头一个被挡下的。
		done, request := p.searchAsync(c, context.Background(), task, twoStageTrack{})
		fetch(request)
		time.Sleep(2 * time.Second)
		if code, data := rpcErrorOf(fetch(request)); code != rpcThrottled || data["retryAfterMs"] != float64(500) {
			t.Fatalf("冷却还剩半秒:%d %v", code, data)
		}
		p.fail(request, rpcPluginError, map[string]any{"code": "SCRIPT_ERROR"})
		if fault := <-done; fault == nil || fault.Status != taskRateLimited || fault.RetryAfterSecs != 3 || !fault.Throttled {
			t.Errorf("取头一个被挡下的:%+v", fault)
		}
		if answers := task.answers(); len(answers) != 12 || answers[11] != (UpstreamAnswer{Throttled: true, RetryAfterSecs: 1}) {
			t.Errorf("半秒进位成一秒:%+v", answers[len(answers)-1])
		}
	})
}
