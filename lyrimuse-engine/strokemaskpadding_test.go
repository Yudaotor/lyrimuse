package main

import (
	"os"
	"regexp"
	"strings"
	"testing"
)

// 描边剪影必须跟被描边的内容吃同一道 padding —— 源码守卫。
//
// 描边图是离屏把内容再排一遍算出来的,尺寸取正文加完留白的那个框。普通 Text 按自然宽度收缩,少一道 padding 也看不出来;
// 逐词行是 WrapLayout,撑满被提议的宽度:剪影少一道 padding 就比正文宽一圈,对唱歌靠边排时文字各贴自己矩形的边,
// 整圈描边甩到一侧(偏 width*2,比描边本身还宽)。纯 SwiftUI 布局行为,没有可抽出来单测的函数,只能钉源码。
func TestStrokeMaskSharesContentPadding(t *testing.T) {
	const p = "../lyrimuse/Sources/lyrimuse/UI/LyricTextStroke.swift"
	raw, err := os.ReadFile(p)
	if err != nil {
		t.Skipf("读不到 %s: %v", p, err)
	}
	body := string(raw)
	content := regexp.MustCompile(`(?m)^\s*content\n(\s*//[^\n]*\n)*\s*\.padding\(width \* 2\)\n`)
	if !content.MatchString(body) {
		t.Error("正文那一份缺 .padding(width * 2)")
	}
	// 剪影那道必须在定尺寸的 .frame 之前:框里先扣掉留白,撑满宽度的内容才跟正文同宽。
	mask := regexp.MustCompile(`silhouette\n(\s*\.[^\n]*\n)*?\s*\.padding\(width \* 2\)\n\s*\.frame\(width: size\.width, height: size\.height\)`)
	if !mask.MatchString(body) {
		t.Error("描边剪影缺 .padding(width * 2),或没放在定尺寸的 .frame 之前 —— 对唱歌的描边会整圈偏到一侧")
	}
	if n := strings.Count(body, ".padding(width * 2)"); n != 2 {
		t.Errorf("期望正文和剪影各一道 .padding(width * 2),实际 %d 次:两道必须成对且同量", n)
	}
}
