package main

import (
	"regexp"
	"testing"
)

// 小数位按 App 侧 LRCParser 的规则:补齐 / 截断到 3 位再当毫秒。1 位小数原来被读成 ×10ms。
func TestLRCFracMsMatchesApp(t *testing.T) {
	cases := map[string]int{"": 0, "5": 500, "05": 50, "50": 500, "123": 123, "1234": 123, "0": 0}
	for in, want := range cases {
		if got := lrcFracMs(in); got != want {
			t.Errorf("lrcFracMs(%q) = %d, want %d", in, got, want)
		}
	}
	m := lrcTimestampCaptureRe.FindStringSubmatch("[01:02.5]x")
	if m == nil || lrcStampMs(m) != 62500 {
		t.Errorf("lrcStampMs([01:02.5]) = %v, want 62500", m)
	}
}

// 过了 99:59 的行(播客)照样是带时间轴的行:认得出、剥得掉、读得出毫秒。四位分钟不认。
func TestLRCTimestampThreeDigitMinutes(t *testing.T) {
	const line = "[100:00.00]过了一百分钟"
	if body := line + "\n[100:05.00]b\n[100:09.00]c"; !isTimedLRC(body) {
		t.Errorf("isTimedLRC(%q) = false, want true", body)
	}
	if got := replaceLRCTimestamps(line, ""); got != "过了一百分钟" {
		t.Errorf("replaceLRCTimestamps(%q) = %q", line, got)
	}
	m := lrcTimestampCaptureRe.FindStringSubmatch("[123:04.5]x")
	if m == nil || lrcStampMs(m) != 7384500 {
		t.Errorf("lrcStampMs([123:04.5]) = %v, want 7384500", m)
	}
	for name, re := range map[string]*regexp.Regexp{"lrcTimestampRe": lrcTimestampRe, "kanaLRCTimeTag": kanaLRCTimeTag,
		"metaLineTimestampRe": metaLineTimestampRe} {
		if got := re.ReplaceAllString(line, ""); got != "过了一百分钟" {
			t.Errorf("%s 没认出三位分钟: %q", name, got)
		}
	}
	if lrcTimestampRe.MatchString("[1000:00.00]x") {
		t.Error("四位分钟不该认成时间戳")
	}
}
