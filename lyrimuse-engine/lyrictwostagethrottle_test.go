package main

import (
	"context"
	"slices"
	"testing"
	"testing/synctest"
	"time"
)

// answer:任务里多了几个上游请求的结果(search / fetch 的脚本里调)。
func (b *fakeStageBackend) answer(answers ...UpstreamAnswer) {
	b.mu.Lock()
	b.upstream = append(b.upstream, answers...)
	b.mu.Unlock()
}

// 一次搜索交的是「没有」,而它名下的请求里有 429、或者有被这个来源自己的闸挡下的:不再换写法,这一轮按被限流记。
// 只有 5xx、没拿到应答的照旧换写法;最后一种写法照旧拿整个任务的请求纠正。
func TestTwoStageStopsRequeryOnceThrottled(t *testing.T) {
	live := ProviderQuery{Artist: "Lyrimuse Test Band", Title: "Paper Lanterns (Live at Fixture Hall)", SourceTitle: "Paper Lanterns (Live at Fixture Hall)", DurationSecs: 215}
	held := UpstreamAnswer{Throttled: true, RetryAfterSecs: 30}
	for name, tc := range map[string]struct {
		cfg TwoStageConfig
		// answers:各次搜索名下的上游请求各得到了什么。
		answers  [][]UpstreamAnswer
		searches int
		want     TaskOutcome
		cooled   []time.Duration
	}{
		"第一种写法就 429": {TwoStageConfig{}, [][]UpstreamAnswer{{{Status: 429, RetryAfterSecs: 12}}}, 1,
			TaskOutcome{Status: taskRateLimited, RetryAfterSecs: 12, Corrected: true}, []time.Duration{12 * time.Second}},
		"429 没说等多久": {TwoStageConfig{}, [][]UpstreamAnswer{{{Status: 429}}}, 1,
			TaskOutcome{Status: taskRateLimited, Corrected: true}, []time.Duration{0}},
		"前一种答了没有、第二种 429:不算答了没有": {TwoStageConfig{}, [][]UpstreamAnswer{{{Status: 200}}, {{Status: 429, RetryAfterSecs: 9}}}, 2,
			TaskOutcome{Status: taskRateLimited, RetryAfterSecs: 9, Corrected: true}, []time.Duration{9 * time.Second}},
		"同一次里 200 和 429 都有也停": {TwoStageConfig{}, [][]UpstreamAnswer{{{Status: 200}, {Status: 429, RetryAfterSecs: 9}}}, 1,
			TaskOutcome{Status: taskRateLimited, RetryAfterSecs: 9, Corrected: true}, []time.Duration{9 * time.Second}},
		"被自己的闸挡下:停,不再让它冷却一次": {TwoStageConfig{}, [][]UpstreamAnswer{{held}}, 1,
			TaskOutcome{Status: taskRateLimited, RetryAfterSecs: 30, Throttled: true, Corrected: true}, nil},
		"429 之后又被挡下:照 429 说的记": {TwoStageConfig{}, [][]UpstreamAnswer{{held, {Status: 429, RetryAfterSecs: 7}}}, 1,
			TaskOutcome{Status: taskRateLimited, RetryAfterSecs: 7, Corrected: true}, []time.Duration{7 * time.Second}},
		"前一种答了没有、第二种被挡下": {TwoStageConfig{}, [][]UpstreamAnswer{{{Status: 404}}, {held}}, 2,
			TaskOutcome{Status: taskRateLimited, RetryAfterSecs: 30, Throttled: true, Corrected: true}, nil},
		"只有 5xx 的照旧换写法": {TwoStageConfig{}, [][]UpstreamAnswer{{{Status: 503}}, {{Status: 500}}, {{Status: 502}}}, 3,
			TaskOutcome{Status: taskUnavailable, Corrected: true}, nil},
		"没拿到应答的照旧换写法": {TwoStageConfig{}, [][]UpstreamAnswer{{{}}, {{}}, {{Status: 200}}}, 3,
			TaskOutcome{Status: taskNotFound}, nil},
		"一个请求都没发的照旧换写法": {TwoStageConfig{}, [][]UpstreamAnswer{nil, nil, nil}, 3,
			TaskOutcome{Status: taskSkipped, Corrected: true}, nil},
		"最后一种写法 429、前面答过:照旧算答了没有": {TwoStageConfig{}, [][]UpstreamAnswer{{{Status: 200}}, {{Status: 200}}, {{Status: 429, RetryAfterSecs: 9}}}, 3,
			TaskOutcome{Status: taskNotFound}, nil},
		"最后一种写法被挡下、前面答过:照旧算答了没有": {TwoStageConfig{}, [][]UpstreamAnswer{{{Status: 200}}, {{Status: 200}}, {held}}, 3,
			TaskOutcome{Status: taskNotFound}, nil},
		"只搜一次的:只被自己的闸挡下也按被限流记": {TwoStageConfig{SelfRequery: true}, [][]UpstreamAnswer{{held}}, 1,
			TaskOutcome{Status: taskRateLimited, RetryAfterSecs: 30, Throttled: true, Corrected: true}, nil},
		"只搜一次的:答过一次就照它说的": {TwoStageConfig{SelfRequery: true}, [][]UpstreamAnswer{{{Status: 200}, held}}, 1,
			TaskOutcome{Status: taskNotFound}, nil},
	} {
		synctest.Test(t, func(t *testing.T) {
			b := &fakeStageBackend{}
			n := 0
			b.search = func(context.Context, *TwoStageQuery) ([]TrackItem, error) {
				if n < len(tc.answers) {
					b.answer(tc.answers[n]...)
				}
				n++
				return nil, nil
			}
			p := newStageProvider(b, tc.cfg)
			_, outcome := p.resolveTask(withBackgroundOutbound(context.Background()), live, RoundEnv{})
			if outcome != tc.want || len(b.queries) != tc.searches || !slices.Equal(b.rateLimited, tc.cooled) {
				t.Errorf("%s:结论 %+v、搜了 %d 次、让后端冷却 %v\n期望 %+v、%d 次、%v", name, outcome, len(b.queries), b.rateLimited, tc.want, tc.searches, tc.cooled)
			}
			if tc.want.Status == taskRateLimited && (p.QueryIndependentFailure() != twoStageFailureRateLimited || p.DiagnosedFailure() != "") {
				t.Errorf("%s:被限流的这一轮补查不再问它,也不显示成脚本出错", name)
			}
		})
	}
}

// 因为限流停下的那一次,前台等得到就把同一种写法重发一遍:重发问成了接着往下换写法,重发还是被限流就到此为止。
// 被自己的闸挡下的也等,但不再让后端冷却。
func TestTwoStageThrottledAttemptIsRetriedOnceInForeground(t *testing.T) {
	right := stageItemWith("1", LyricsPayload{Lines: twoStageLRC})
	for name, tc := range map[string]struct {
		first    UpstreamAnswer
		second   []UpstreamAnswer
		want     TaskOutcome
		searches []string
		cooled   []time.Duration
	}{
		"429 等完重发、这回答了没有、换写法找到": {UpstreamAnswer{Status: 429, RetryAfterSecs: 1}, []UpstreamAnswer{{Status: 200}}, TaskOutcome{Status: taskFound},
			[]string{"primary 1/2 Paper Lanterns|Lyrimuse Test Band", "primary 1/2 Paper Lanterns|Lyrimuse Test Band", "titleOnly 2/2 Paper Lanterns|"}, []time.Duration{time.Second}},
		"429 等完重发还是 429": {UpstreamAnswer{Status: 429, RetryAfterSecs: 1}, []UpstreamAnswer{{Status: 429, RetryAfterSecs: 1}}, TaskOutcome{Status: taskRateLimited, RetryAfterSecs: 1, Corrected: true},
			[]string{"primary 1/2 Paper Lanterns|Lyrimuse Test Band", "primary 1/2 Paper Lanterns|Lyrimuse Test Band"}, []time.Duration{time.Second, time.Second}},
		"被挡下的等完重发、这回答了没有、换写法找到": {UpstreamAnswer{Throttled: true, RetryAfterSecs: 1}, []UpstreamAnswer{{Status: 200}}, TaskOutcome{Status: taskFound},
			[]string{"primary 1/2 Paper Lanterns|Lyrimuse Test Band", "primary 1/2 Paper Lanterns|Lyrimuse Test Band", "titleOnly 2/2 Paper Lanterns|"}, nil},
	} {
		synctest.Test(t, func(t *testing.T) {
			saved := lrclibRetryJitter
			lrclibRetryJitter = func() float64 { return 0.2 }
			defer func() { lrclibRetryJitter = saved }()
			b := &fakeStageBackend{}
			n := 0
			b.search = func(_ context.Context, q *TwoStageQuery) ([]TrackItem, error) {
				n++
				switch {
				case n == 1:
					b.answer(tc.first)
				case n == 2:
					b.answer(tc.second...)
				default:
					b.answer(UpstreamAnswer{Status: 200})
					return []TrackItem{right}, nil
				}
				return nil, nil
			}
			start := time.Now()
			_, outcome := newStageProvider(b, TwoStageConfig{}).resolveTask(context.Background(), stageTestQuery, RoundEnv{})
			if got := b.searches(); outcome != tc.want || !slices.Equal(got, tc.searches) || !slices.Equal(b.rateLimited, tc.cooled) {
				t.Errorf("%s:结论 %+v、搜索 %v、让后端冷却 %v\n期望 %+v、%v、%v", name, outcome, got, b.rateLimited, tc.want, tc.searches, tc.cooled)
			}
			if waited := time.Since(start); waited != 1200*time.Millisecond {
				t.Errorf("%s:等了 %s,期望一秒加两成抖动", name, waited)
			}
		})
	}
}

// 后端报的被限流如果是它自己的闸挡下的(Throttled):结论带着这个标记,不再让后端冷却;搜索和取词两段都一样。
// 不带标记的照旧让后端冷却。
func TestTwoStageThrottledFailureDoesNotCoolTheSourceAgain(t *testing.T) {
	throttled := &StageError{Status: taskRateLimited, RetryAfterSecs: 30, Throttled: true}
	said := &StageError{Status: taskRateLimited, RetryAfterSecs: 30}
	for name, tc := range map[string]struct {
		search, fetch *StageError
		want          TaskOutcome
		cooled        []time.Duration
	}{
		"搜索被自己的闸挡下": {throttled, nil, TaskOutcome{Status: taskRateLimited, RetryAfterSecs: 30, Throttled: true}, nil},
		"取词被自己的闸挡下": {nil, throttled, TaskOutcome{Status: taskRateLimited, RetryAfterSecs: 30, Throttled: true}, nil},
		"搜索时对方说限流":  {said, nil, TaskOutcome{Status: taskRateLimited, RetryAfterSecs: 30}, []time.Duration{30 * time.Second}},
		"取词时对方说限流":  {nil, said, TaskOutcome{Status: taskRateLimited, RetryAfterSecs: 30}, []time.Duration{30 * time.Second}},
	} {
		b := &fakeStageBackend{upstream: answeredOK}
		b.search = func(context.Context, *TwoStageQuery) ([]TrackItem, error) {
			if tc.search != nil {
				return nil, tc.search
			}
			return []TrackItem{stageItem("1")}, nil
		}
		b.fetch = func(context.Context, *TwoStageQuery, TrackItem) (*LyricsPayload, error) { return nil, tc.fetch }
		_, outcome := newStageProvider(b, TwoStageConfig{}).resolveTask(context.Background(), stageTestQuery, RoundEnv{})
		if outcome != tc.want || len(b.queries) != 1 || !slices.Equal(b.rateLimited, tc.cooled) {
			t.Errorf("%s:结论 %+v、搜了 %d 次、让后端冷却 %v\n期望 %+v、1 次、%v", name, outcome, len(b.queries), b.rateLimited, tc.want, tc.cooled)
		}
	}
}

func TestTwoStageThrottledAnswer(t *testing.T) {
	held := UpstreamAnswer{Throttled: true, RetryAfterSecs: 30}
	for name, tc := range map[string]struct {
		answers []UpstreamAnswer
		want    UpstreamAnswer
		ok      bool
	}{
		"没有请求":            {nil, UpstreamAnswer{}, false},
		"都答了":             {[]UpstreamAnswer{{Status: 200}, {Status: 404}}, UpstreamAnswer{}, false},
		"5xx 和没拿到应答的不算":   {[]UpstreamAnswer{{Status: 503, RetryAfterSecs: 5}, {}, {Status: 428}, {Status: 430}}, UpstreamAnswer{}, false},
		"取头一个 429":        {[]UpstreamAnswer{{Status: 200}, {Status: 429, RetryAfterSecs: 3}, {Status: 429, RetryAfterSecs: 8}}, UpstreamAnswer{Status: 429, RetryAfterSecs: 3}, true},
		"429 排在被挡下的前面":    {[]UpstreamAnswer{held, {Status: 429, RetryAfterSecs: 3}}, UpstreamAnswer{Status: 429, RetryAfterSecs: 3}, true},
		"没有 429 取头一个被挡下的": {[]UpstreamAnswer{{}, held, {Throttled: true, RetryAfterSecs: 1}}, held, true},
	} {
		if got, ok := twoStageThrottledAnswer(tc.answers); got != tc.want || ok != tc.ok {
			t.Errorf("%s:%+v %v,期望 %+v %v", name, got, ok, tc.want, tc.ok)
		}
	}
}
