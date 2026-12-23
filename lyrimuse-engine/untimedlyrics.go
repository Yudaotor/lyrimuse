package main

import (
	"slices"
	"strings"
)

// untimedLyricsMinLines:不带时间戳的歌词至少要这么多行正文才交出去。网易云 / QQ 对没词的歌会给一两行的占位
// (「N/A」、一句口白提示),这道线把它们挡掉。
const untimedLyricsMinLines = 3

// untimedLyricsText 把源给的「不带时间戳的歌词」(网易云 / QQ 只有纯文本时)理成可以当 plainOnly 交出去的正文:
// 统一换行,去掉 [ti:] 这类元数据标签行、行首零星的时间戳和署名行,连续的空行收成一行。正文不到
// untimedLyricsMinLines 行,或者整份是纯音乐占位,返回空串。
func untimedLyricsText(raw string) string {
	if isInstrumentalPlaceholderLyric(raw) {
		return ""
	}
	out, body := untimedLyricsLines(raw)
	if body < untimedLyricsMinLines {
		return ""
	}
	return strings.TrimSpace(strings.Join(out, "\n"))
}

// untimedLyricsLines:untimedLyricsText 的整理那一步 —— 去掉元数据标签行、时间戳、署名行,连续的空行收成一个空串;body 是
// 正文行数(不算空行)。
func untimedLyricsLines(raw string) (out []string, body int) {
	for _, l := range strings.Split(strings.NewReplacer("\r\n", "\n", "\r", "\n").Replace(raw), "\n") {
		if isLRCMetaTagLine(l) {
			continue
		}
		l = strings.TrimSpace(replaceLRCTimestamps(l, ""))
		if l == "" {
			if len(out) > 0 && out[len(out)-1] != "" {
				out = append(out, "")
			}
			continue
		}
		if isCreditLine(l) {
			continue
		}
		out = append(out, l)
		body++
	}
	return out, body
}

// plainTextWithoutLyrics:只有纯文本的候选里其实没有歌词,不能自动兜底采纳 —— 整理(untimedLyricsLines)后一行正文都没有,
// 是一份 XML / JSON 源码(lyricTextIsMarkup),是纯音乐占位(isInstrumentalPlaceholderLyric)或「暂无歌词」这类占位(lyricPlaceholderLines),或者不到
// untimedLyricsMinLines 行、每一行都只是歌名 title(可带「 - 歌手」)。不按行数一刀切:一两句的真歌词(经文、念白、一句
// 反复唱的副歌)也有。见 09 章决策 449。
func plainTextWithoutLyrics(raw, title string) bool {
	if isInstrumentalPlaceholderLyric(raw) || lyricTextIsMarkup(raw) {
		return true
	}
	out, body := untimedLyricsLines(raw)
	if body >= untimedLyricsMinLines {
		return false
	}
	names := slices.DeleteFunc([]string{normLoose(title), normLoose(stripParens(title))}, func(n string) bool { return n == "" })
	for _, l := range out {
		if l == "" || lyricPlaceholderLines[l] {
			continue
		}
		head, _, _ := strings.Cut(l, " - ")
		if !slices.Contains(names, normLoose(head)) {
			return false
		}
	}
	return true
}
