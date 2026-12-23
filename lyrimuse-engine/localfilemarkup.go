package main

import (
	"encoding/json"
	"encoding/xml"
	"errors"
	"io"
	"regexp"
	"strings"
)

// 音乐文件标签的歌词栏里放的不是歌词文字、而是一份 XML / JSON 的情况。TTML 照手动导入那样解析(parseAMLLTTMLFor:逐字、译文、
// 罗马音、背景人声都带上),不带时间的 TTML 取正文当纯文本;别的一律不当歌词,不然源码会显示在歌词窗口里。
// 标签读出来的原文(localFileTags.lyrics)不改:写回歌词要按它判文件里有没有、写进去的对不对。见 09 章决策 533。

// lyricMarkupHead:一眼就是 XML 的开头(截断、写坏的也算):XML 声明、文档类型、<tt> 根。
var lyricMarkupHead = regexp.MustCompile(`(?i)^(?:<\?xml\b|<!doctype\b|<(?:tt:)?tt[\s:>])`)

// lyricTextIsMarkup:这段文字是 XML / JSON,不是歌词。开头像 XML(lyricMarkupHead),或者整段是合法的 XML / JSON
// (「<3 you」「[Verse 1]」「{intro}」这类歌词不是)。JSON 只认整段合法的:网易云的 LRC 开头几行署名就是一行一个 JSON 对象。
func lyricTextIsMarkup(text string) bool {
	s := strings.TrimSpace(strings.TrimPrefix(text, "\ufeff"))
	if s == "" {
		return false
	}
	if lyricMarkupHead.MatchString(s) {
		return true
	}
	switch s[0] {
	case '<':
		return wellFormedXML(s)
	case '{', '[':
		return json.Valid([]byte(s))
	}
	return false
}

// wellFormedXML:整段从头到尾是合法的 XML,至少有一个元素。
func wellFormedXML(s string) bool {
	d := xml.NewDecoder(strings.NewReader(s))
	elements := 0
	for {
		tok, err := d.Token()
		if errors.Is(err, io.EOF) {
			return elements > 0
		}
		if err != nil {
			return false
		}
		if _, ok := tok.(xml.EndElement); ok {
			elements++
		}
	}
}

// localFileMarkupLyrics:标签里的 TTML 解析成歌词。timed 为假时 r.lrc 是不带时间的正文;不是 TTML、解析不出一行为 ok = false。
func localFileMarkupLyrics(text string) (r amllResult, timed, ok bool) {
	s := strings.TrimPrefix(text, "\ufeff")
	if r, ok = parseAMLLTTMLFor(s, features().LyricsTranslationLanguage); ok {
		return r, true, true
	}
	plain := applemusicPlainLyrics(s)
	return amllResult{lrc: plain}, false, plain != ""
}

// localFileLyricsTimed:本地文件的这份歌词带不带时间轴:LRC 的时间标签,或者带时间的 TTML。
func localFileLyricsTimed(text string) bool {
	if lyricTextIsMarkup(text) {
		_, timed, _ := localFileMarkupLyrics(text)
		return timed
	}
	return localFileLRCTimestamp.MatchString(text)
}

// embeddedLyricsPick:一份标签里有几处歌词时留哪处:带时间的最前,然后是歌词文字,认不出的标记语言只在没有别的时交;
// 同一档取先读到的。
type embeddedLyricsPick struct{ timed, plain, markup string }

func (p *embeddedLyricsPick) keep(text string) {
	dst := &p.plain
	switch {
	case strings.TrimSpace(text) == "":
		return
	case localFileLyricsTimed(text):
		dst = &p.timed
	case lyricTextIsMarkup(text):
		if _, _, ok := localFileMarkupLyrics(text); !ok {
			dst = &p.markup
		}
	}
	if *dst == "" {
		*dst = text
	}
}

func (p *embeddedLyricsPick) best() string {
	for _, s := range []string{p.timed, p.plain, p.markup} {
		if s != "" {
			return s
		}
	}
	return ""
}
