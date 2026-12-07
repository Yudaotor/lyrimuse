package main

import "strings"

// 下面几个函数是热路径上几条正则 ReplaceAllString 的手写版,结果跟正则逐字节相同(lyricmarkstrip_test.go 对拍)。
// 改对应的正则时这里同步改,反过来一样。见 15 章决策 158。

// asciiDigitRun:s[i:] 开头连续几个 ASCII 数字(正则 \d 只认 ASCII)。
func asciiDigitRun(s string, i int) int {
	n := 0
	for i+n < len(s) && s[i+n] >= '0' && s[i+n] <= '9' {
		n++
	}
	return n
}

// replaceScanned 把 s 里每个从 anchors 中某个字节起、matchEnd 认得出的片段换成 repl,从左往右、互不重叠,
// 跟 ReplaceAllString 一样。matchEnd 返回片段结尾(不含),认不出返回 -1。片段只从 ASCII 字节起,按字节找
// 跟正则按字符找落在同样的位置(ASCII 字节不会是多字节字符的一部分,非法字节也不会吞掉它)。
func replaceScanned(s, repl, anchors string, matchEnd func(s string, i int) int) string {
	var b strings.Builder
	last := -1
	for i := 0; i < len(s); {
		k := strings.IndexAny(s[i:], anchors)
		if k < 0 {
			break
		}
		i += k
		e := matchEnd(s, i)
		if e < 0 {
			i++
			continue
		}
		if last < 0 {
			b.Grow(len(s))
			last = 0
		}
		b.WriteString(s[last:i])
		b.WriteString(repl)
		last, i = e, e
	}
	if last < 0 {
		return s
	}
	b.WriteString(s[last:])
	return b.String()
}

// lrcTimestampEnd:lrcTimestampRe(`\[\d{1,2}:\d{2}(?:[.:]\d{1,3})?\]`)从 s[i] 起的匹配结尾。
func lrcTimestampEnd(s string, i int) int {
	if s[i] != '[' {
		return -1
	}
	j := i + 1
	n := asciiDigitRun(s, j)
	if n < 1 || n > 2 {
		return -1
	}
	j += n
	if j >= len(s) || s[j] != ':' {
		return -1
	}
	j++
	if asciiDigitRun(s, j) < 2 {
		return -1
	}
	j += 2
	if j < len(s) && (s[j] == '.' || s[j] == ':') {
		m := asciiDigitRun(s, j+1)
		if m >= 1 && m <= 3 && j+1+m < len(s) && s[j+1+m] == ']' {
			return j + 2 + m
		}
		return -1
	}
	if j < len(s) && s[j] == ']' {
		return j + 1
	}
	return -1
}

// replaceLRCTimestamps = replaceLRCTimestamps(s, repl)。
func replaceLRCTimestamps(s, repl string) string {
	return replaceScanned(s, repl, "[", lrcTimestampEnd)
}

// yrcWordTokenEnd:yrcWordTokenRe(`\((\d+),(\d+),(\d+)\)`)从 s[i] 起的匹配结尾。
func yrcWordTokenEnd(s string, i int) int {
	if s[i] != '(' {
		return -1
	}
	j := i + 1
	for k := 0; k < 3; k++ {
		n := asciiDigitRun(s, j)
		if n == 0 {
			return -1
		}
		j += n
		want := byte(',')
		if k == 2 {
			want = ')'
		}
		if j >= len(s) || s[j] != want {
			return -1
		}
		j++
	}
	return j
}

// stripYRCWordTokens = yrcWordTokenRe.ReplaceAllString(s, "")。
func stripYRCWordTokens(s string) string {
	return replaceScanned(s, "", "(", yrcWordTokenEnd)
}

// stripYRCLineHead = yrcLineTimeRegex.ReplaceAllString(s, ""):去掉行首的 `[起点,时长]`,只认行首。
func stripYRCLineHead(s string) string {
	if len(s) == 0 || s[0] != '[' {
		return s
	}
	j := 1
	for k := 0; k < 2; k++ {
		n := asciiDigitRun(s, j)
		if n == 0 {
			return s
		}
		j += n
		want := byte(',')
		if k == 1 {
			want = ']'
		}
		if j >= len(s) || s[j] != want {
			return s
		}
		j++
	}
	return s[j:]
}

// lyricTimingMarkEnd:lyricTimingMarkRe(`\[[^\]]*\]|\(\d+,\d+(?:,\d+)?\)`)从 s[i] 起的匹配结尾。
// 方括号那支到后面第一个 `]` 为止,中间什么都行(含换行、非法字节)。
func lyricTimingMarkEnd(s string, i int) int {
	if s[i] == '[' {
		k := strings.IndexByte(s[i+1:], ']')
		if k < 0 {
			return -1
		}
		return i + 2 + k
	}
	j := i + 1
	for k := 0; k < 2; k++ {
		n := asciiDigitRun(s, j)
		if n == 0 {
			return -1
		}
		j += n
		if k == 0 {
			if j >= len(s) || s[j] != ',' {
				return -1
			}
			j++
		}
	}
	if j < len(s) && s[j] == ',' {
		m := asciiDigitRun(s, j+1)
		if m >= 1 && j+1+m < len(s) && s[j+1+m] == ')' {
			return j + 2 + m
		}
		return -1
	}
	if j < len(s) && s[j] == ')' {
		return j + 1
	}
	return -1
}

// replaceLyricTimingMarks = lyricTimingMarkRe.ReplaceAllString(s, repl)。
func replaceLyricTimingMarks(s, repl string) string {
	return replaceScanned(s, repl, "[(", lyricTimingMarkEnd)
}

// hasLabelColon:行里有没有半角或全角冒号。署名那几条正则(isCreditLine、isRelaxedCreditLine、isCreditTableLine
// 里冒号结尾的那些)都要冒号,没有就不用跑;normalizeHanCompat 不会造出或去掉冒号。
func hasLabelColon(text string) bool {
	return strings.IndexByte(text, ':') >= 0 || strings.Contains(text, "：")
}
