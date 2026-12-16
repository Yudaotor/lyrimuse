package main

import (
	"context"
	"errors"
	"sync/atomic"
	"testing"
	"time"
)

func useFakeOnDevice(t *testing.T, fake func(context.Context, string, string, []string) ([]string, error)) {
	t.Helper()
	savedTranslator, savedTimeout := onDeviceTranslator, onDeviceTranslateTimeout
	onDeviceSkips.reset()
	onDeviceTranslator = fake
	t.Cleanup(func() {
		onDeviceTranslator, onDeviceTranslateTimeout = savedTranslator, savedTimeout
		onDeviceSkips.reset()
	})
}

// translateOnDeviceByScript 把 texts 整批送端上翻译,返回整组没翻成的下标。
func translateOnDeviceByScript(ctx context.Context, target string, texts, out []string, sources translationSources) []int {
	idx := make([]int, len(texts))
	for i := range idx {
		idx[i] = i
	}
	pending, _ := translateOnDeviceFor(ctx, target, texts, idx, out, sources)
	return pending
}

var onDeviceSkipTexts = []string{"I found a secret note", "It's supernatural"}

// 端上翻译卡住:到这一组自己的时限就放手交给网络,而且接下来一段时间不再起 helper。
func TestOnDeviceTimeoutFallsBackAndIsRemembered(t *testing.T) {
	var calls int32
	useFakeOnDevice(t, func(ctx context.Context, _, _ string, _ []string) ([]string, error) {
		atomic.AddInt32(&calls, 1)
		<-ctx.Done()
		return nil, ctx.Err()
	})
	onDeviceTranslateTimeout = 50 * time.Millisecond

	out := make([]string, len(onDeviceSkipTexts))
	started := time.Now()
	pending := translateOnDeviceByScript(context.Background(), "zh-CN", onDeviceSkipTexts, out, translationSources{})
	if took := time.Since(started); took > 2*time.Second {
		t.Fatalf("卡住的端上翻译拖了 %s,没按这一组的时限放手", took)
	}
	if len(pending) != len(onDeviceSkipTexts) {
		t.Fatalf("超时的那组要整组交给网络: pending=%v", pending)
	}
	_ = translateOnDeviceByScript(context.Background(), "zh-CN", onDeviceSkipTexts, make([]string, len(onDeviceSkipTexts)), translationSources{})
	if got := atomic.LoadInt32(&calls); got != 1 {
		t.Fatalf("超时之后还在起 helper: 调了 %d 次", got)
	}
}

// 语言包没装:记住,下一首同一种文字直接走网络。
func TestOnDevicePackMissingIsRemembered(t *testing.T) {
	var calls int32
	useFakeOnDevice(t, func(context.Context, string, string, []string) ([]string, error) {
		atomic.AddInt32(&calls, 1)
		return nil, errOnDevicePackMissing
	})
	if !errors.Is(errOnDevicePackMissing, errOnDeviceUnavailable) {
		t.Fatal("语言包没装也得算端上走不通,调用方才会安静退回网络")
	}
	for i := 0; i < 3; i++ {
		pending := translateOnDeviceByScript(context.Background(), "zh-CN", onDeviceSkipTexts, make([]string, len(onDeviceSkipTexts)), translationSources{})
		if len(pending) != len(onDeviceSkipTexts) {
			t.Fatalf("第 %d 次: 没翻成的组要交给网络, pending=%v", i, pending)
		}
	}
	if got := atomic.LoadInt32(&calls); got != 1 {
		t.Fatalf("语言包没装之后还在每首都问: 调了 %d 次", got)
	}
}

// 别的「走不通」(系统太老、源语言认不出、helper 不在)不记:那些要么立刻就返回,要么跟这一首的内容有关。
func TestOnDeviceOtherUnavailableIsNotRemembered(t *testing.T) {
	var calls int32
	useFakeOnDevice(t, func(context.Context, string, string, []string) ([]string, error) {
		atomic.AddInt32(&calls, 1)
		return nil, errOnDeviceUnavailable
	})
	for i := 0; i < 2; i++ {
		translateOnDeviceByScript(context.Background(), "zh-CN", onDeviceSkipTexts, make([]string, len(onDeviceSkipTexts)), translationSources{})
	}
	if got := atomic.LoadInt32(&calls); got != 2 {
		t.Fatalf("不该记住的不可用被记住了: 调了 %d 次", got)
	}
}

// 整首的额度先用完时不算这一组超时,不记。
func TestOnDeviceParentDeadlineIsNotRemembered(t *testing.T) {
	useFakeOnDevice(t, func(ctx context.Context, _, _ string, _ []string) ([]string, error) {
		<-ctx.Done()
		return nil, ctx.Err()
	})
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()
	translateOnDeviceByScript(ctx, "zh-CN", onDeviceSkipTexts, make([]string, len(onDeviceSkipTexts)), translationSources{})
	if onDeviceSkips.skipping(onDeviceSkipSource(translationScript(onDeviceSkipTexts[0]), ""), appleLangCode("zh-CN"), time.Now()) {
		t.Fatal("整首到点不是端上这一组的问题,不该被记住")
	}
}

// 记「走不通」用的文字系统跟分组同一个口径:汉字为主的混排行记在汉字名下。
func TestOnDeviceSkipKeyFollowsTranslationScript(t *testing.T) {
	useFakeOnDevice(t, func(context.Context, string, string, []string) ([]string, error) {
		return nil, errOnDevicePackMissing
	})
	translateOnDeviceByScript(context.Background(), "en", []string{"跟着我Flow"}, make([]string, 1), translationSources{})
	if !onDeviceSkips.skipping(onDeviceSkipSource(scriptHan, ""), appleLangCode("en"), time.Now()) {
		t.Fatal("汉字为主的混排行该记在汉字名下")
	}
}

func TestOnDeviceSkipExpires(t *testing.T) {
	onDeviceSkips.reset()
	t.Cleanup(onDeviceSkips.reset)
	t0 := time.Unix(1_800_000_000, 0)
	latin := onDeviceSkipSource(translationScript("hello"), "")
	onDeviceSkips.note(latin, "zh-Hans", t0)
	if !onDeviceSkips.skipping(latin, "zh-Hans", t0.Add(onDeviceSkipFor-time.Minute)) {
		t.Fatal("记住期间应当跳过")
	}
	if onDeviceSkips.skipping(latin, "zh-Hans", t0.Add(onDeviceSkipFor+time.Minute)) {
		t.Fatal("过了期限要重新问一次(用户可能刚装了语言包)")
	}
	if onDeviceSkips.skipping(latin, "ja", t0) {
		t.Fatal("别的目标语言不受影响")
	}
	if onDeviceSkips.skipping(onDeviceSkipSource(translationScript("你好"), ""), "zh-Hans", t0) {
		t.Fatal("别的文字系统不受影响")
	}
}

// 识别出源语言时按源语言记:土耳其语包没装,德语照样走端上;源语言原样交给 helper。
func TestOnDeviceSkipKeyedBySourceLanguage(t *testing.T) {
	var sources []string
	useFakeOnDevice(t, func(_ context.Context, source, _ string, lines []string) ([]string, error) {
		sources = append(sources, source)
		if source == "tr" {
			return nil, errOnDevicePackMissing
		}
		return []string{"I love you so much"}, nil
	})
	tr := []string{"Seni seviyorum çok"}
	de := []string{"Ich liebe dich so sehr"}
	translateOnDeviceByScript(context.Background(), "en", tr, make([]string, 1), translationSources{scripts: map[lyricScript]string{scriptLatin: "tr"}})
	translateOnDeviceByScript(context.Background(), "en", tr, make([]string, 1), translationSources{scripts: map[lyricScript]string{scriptLatin: "tr"}})
	out := make([]string, 1)
	pending := translateOnDeviceByScript(context.Background(), "en", de, out, translationSources{scripts: map[lyricScript]string{scriptLatin: "de"}})
	if len(pending) != 0 || out[0] == "" {
		t.Fatalf("土耳其语包没装连累了德语: pending=%v out=%q", pending, out)
	}
	if want := []string{"tr", "de"}; len(sources) != 2 || sources[0] != want[0] || sources[1] != want[1] {
		t.Fatalf("交给 helper 的源语言 = %q,要 %q(第二次土耳其语该直接跳过)", sources, want)
	}
}

// 交给 helper 识别的组缺包 / 缺模型:按 helper 报回来的源语言记,不按文字系统记。缺西班牙语那份不该连累同是拉丁字母的英语歌。
func TestOnDeviceMissingKeyedByHelperDetectedSource(t *testing.T) {
	for _, tc := range []struct {
		name    string
		missing error
		stage   func(ctx context.Context, target string, texts []string, out []string) []int
	}{
		{"端上翻译", errOnDevicePackMissing, func(ctx context.Context, target string, texts, out []string) []int {
			return translateOnDeviceByScript(ctx, target, texts, out, translationSources{})
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var calls int32
			useFakeOnDevice(t, func(_ context.Context, _, _ string, lines []string) ([]string, error) {
				atomic.AddInt32(&calls, 1)
				if lines[0] == "Te quiero tanto" {
					return nil, withMissingSource(tc.missing, "es")
				}
				return []string{"我非常爱你"}, nil
			})
			tc.stage(context.Background(), "zh-CN", []string{"Te quiero tanto"}, make([]string, 1))
			out := make([]string, 1)
			if pending := tc.stage(context.Background(), "zh-CN", []string{"I love you so much"}, out); len(pending) != 0 || out[0] == "" {
				t.Fatalf("缺西班牙语连累了英语: pending=%v out=%q", pending, out)
			}
			if atomic.LoadInt32(&calls) != 2 {
				t.Fatalf("英语那组该照常起 helper: %d 次", calls)
			}
			if !onDeviceSkips.skipping("es", appleLangCode("zh-CN"), time.Now()) {
				t.Fatal("按 helper 认出来的西班牙语记下")
			}
			if onDeviceSkips.skipping(onDeviceSkipSource(scriptLatin, ""), appleLangCode("zh-CN"), time.Now()) {
				t.Fatal("不该按拉丁字母整组记")
			}
		})
	}
}
