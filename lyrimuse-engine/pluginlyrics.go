package main

import (
	"bytes"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"math"
	"net/url"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"
)

// 插件协议里的 Item 和 LyricsResult 怎么变成两段式适配器认的 TrackItem / LyricsPayload。plugin-host 交回来的每个字节都
// 不可信:这里逐字段校验,某一栏类型不对就不要这一栏,别的栏照用;协议里没有的字段原样留在条目的原文里(带回
// lyrics/getLyrics),不读。见 09 章决策 402。

const (
	// pluginMaxItems:一次 lyrics/search 最多收几条。
	pluginMaxItems = 50
	// pluginMaxItemBytes:单条 Item(不算 lyrics)序列化后的上限。
	pluginMaxItemBytes = 65536
	// pluginMaxTextBytes:LyricsResult 里每个文本栏的上限。
	pluginMaxTextBytes = 2097152
	// pluginMaxTimelineLines:timeline 最多几行。
	pluginMaxTimelineLines = 5000
	// pluginTimelineWordSlackMs:timeline 的一个词超出所在行的起止这么多毫秒以上,这一行的逐字不要。
	pluginTimelineWordSlackMs = 50
	// pluginMaxLinkBytes:LyricsResult 里一个地址栏(coverURL、pageURL)的上限。
	pluginMaxLinkBytes = 2048
	// pluginMaxArtistNameRunes:canonicalArtist 最多几个字符。
	pluginMaxArtistNameRunes = 100
)

// 逐字歌词的三种格式(LyricsResult.words.format)。
const (
	pluginWordsTimeline = "timeline"
	pluginWordsTTML     = "ttml"
	pluginWordsLRCA2    = "lrc-a2"
)

// pluginWordFormats:握手时报的、引擎收得下的逐字格式。
var pluginWordFormats = []string{pluginWordsTimeline, pluginWordsTTML, pluginWordsLRCA2}

// pluginLyricsDecoder 带着校验时要对照的两样:清单的白名单(coverURL、pageURL 的主机要在里面)、用户要的译文语言。
type pluginLyricsDecoder struct {
	hosts  pluginHostRules
	target string
}

// pluginDeclaredLink 核一个要存下来、给人点开或给 App 取图的地址:https、不带用户名密码、不超过 pluginMaxLinkBytes,
// 协议 / 主机 / 端口对得上清单 hosts 里的一条规则。过了交原文,没过交空串。LyricsResult 的 coverURL、pageURL 解码时
// 过它;手动采纳候选时 App 带回来的来源页地址再过一遍(twoStageProvider.VerifiedPageURL)。
func pluginDeclaredLink(hosts pluginHostRules, raw string) string {
	if raw == "" || len(raw) > pluginMaxLinkBytes || strings.ContainsFunc(raw, func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) }) {
		return ""
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.User != nil || u.Hostname() == "" {
		return ""
	}
	if _, listed := hosts.match(u); !listed {
		return ""
	}
	return raw
}

// pluginPlainName 把一个名字当纯文本收:去掉首尾空白之后非空、不超过 pluginMaxArtistNameRunes 个字符、里面没有控制字符和
// 换行(含 U+2028 / U+2029)。不合规交空串。
func pluginPlainName(raw string) string {
	name := strings.TrimSpace(raw)
	if name == "" || utf8.RuneCountInString(name) > pluginMaxArtistNameRunes || !utf8.ValidString(name) ||
		strings.ContainsFunc(name, func(r rune) bool { return unicode.IsControl(r) || r == '\u2028' || r == '\u2029' }) {
		return ""
	}
	return name
}

// pluginJSONString:raw 是 JSON 字符串时交它的值。
func pluginJSONString(raw json.RawMessage) (string, bool) {
	var s string
	if len(raw) == 0 || raw[0] != '"' || json.Unmarshal(raw, &s) != nil {
		return "", false
	}
	return s, true
}

// pluginJSONNumber:raw 是有限的 JSON 数字时交它的值。
func pluginJSONNumber(raw json.RawMessage) (float64, bool) {
	var n float64
	if len(raw) == 0 || raw[0] == 'n' || json.Unmarshal(raw, &n) != nil || math.IsInf(n, 0) || math.IsNaN(n) {
		return 0, false
	}
	return n, true
}

// pluginJSONBool:raw 是 JSON 布尔值时交它的值。
func pluginJSONBool(raw json.RawMessage) (value, ok bool) {
	switch string(raw) {
	case "true":
		return true, true
	case "false":
		return false, true
	}
	return false, false
}

// pluginJSONObject:raw 是 JSON 对象时交它的各个字段。
func pluginJSONObject(raw json.RawMessage) (map[string]json.RawMessage, bool) {
	var obj map[string]json.RawMessage
	if len(raw) == 0 || raw[0] != '{' || json.Unmarshal(raw, &obj) != nil {
		return nil, false
	}
	return obj, true
}

// pluginSongLanguage 把条目的 language(BCP 47)折成引擎做语种版本判决认的两个取值,别的取值不参与、交空串。
func pluginSongLanguage(tag string) string {
	switch strings.ToLower(strings.TrimSpace(tag)) {
	case "cmn", "zh-cmn", "zh-hans":
		return songLanguageMandarin
	case "yue", "zh-yue":
		return songLanguageCantonese
	}
	return ""
}

// items 把 lyrics/search 的 result 变成条目。result 里没有 items 或者它不是数组时 ok 为 false(任务按后端出错记)。
// id、title、artist 缺了或类型不对的条目丢掉,可选字段类型不对的当没给;只收前 pluginMaxItems 条。
func (d pluginLyricsDecoder) items(result json.RawMessage) (items []TrackItem, ok bool) {
	obj, isObj := pluginJSONObject(result)
	var list []json.RawMessage
	if !isObj || len(obj["items"]) == 0 || obj["items"][0] != '[' || json.Unmarshal(obj["items"], &list) != nil {
		return nil, false
	}
	for _, raw := range list[:min(len(list), pluginMaxItems)] {
		if item, ok := d.item(raw); ok {
			items = append(items, item)
		}
	}
	return items, true
}

// item 校验一条。Opaque 里是这一条去掉 lyrics 之后的原文,lyrics/getLyrics 原样带回。
func (d pluginLyricsDecoder) item(raw json.RawMessage) (TrackItem, bool) {
	fields, ok := pluginJSONObject(raw)
	if !ok {
		return TrackItem{}, false
	}
	id, okID := pluginJSONString(fields["id"])
	title, okTitle := pluginJSONString(fields["title"])
	artist, okArtist := pluginJSONString(fields["artist"])
	if !okID || !okTitle || !okArtist || id == "" || title == "" {
		return TrackItem{}, false
	}
	item := TrackItem{ID: id, Title: title, Artist: artist}
	item.Album, _ = pluginJSONString(fields["album"])
	item.ISRC, _ = pluginJSONString(fields["isrc"])
	if secs, ok := pluginJSONNumber(fields["durationSecs"]); ok && secs > 0 {
		item.DurationSecs = secs
	}
	if lang, ok := pluginJSONString(fields["language"]); ok {
		item.Language = pluginSongLanguage(lang)
	}
	if synced, ok := pluginJSONBool(fields["hasSynced"]); ok {
		item.HasSynced = &synced
	}
	if lyrics, ok := pluginJSONObject(fields["lyrics"]); ok {
		item.Lyrics = d.payload(lyrics)
	}
	delete(fields, "lyrics")
	opaque, err := json.Marshal(fields)
	if err != nil || len(opaque) > pluginMaxItemBytes {
		return TrackItem{}, false
	}
	item.Opaque = json.RawMessage(opaque)
	return item, true
}

// lyrics 把 lyrics/getLyrics 的 result 变成一份歌词。result 里没有 lyrics 或者它不是对象时 ok 为 false。
func (d pluginLyricsDecoder) lyrics(result json.RawMessage) (payload *LyricsPayload, ok bool) {
	obj, isObj := pluginJSONObject(result)
	if !isObj {
		return nil, false
	}
	lyrics, isObj := pluginJSONObject(obj["lyrics"])
	if !isObj {
		return nil, false
	}
	return d.payload(lyrics), true
}

// text:一个文本栏。不是字符串、是空的、超过 pluginMaxTextBytes 的不要。
func pluginLyricsText(raw json.RawMessage) string {
	s, ok := pluginJSONString(raw)
	if !ok || len(s) > pluginMaxTextBytes || strings.TrimSpace(s) == "" {
		return ""
	}
	return s
}

// payload 校验一份 LyricsResult。先后:逐字(words)定下带时间轴的正文和它自带的译文、读音、背景人声、作者;逐字没
// 给出正文时用逐行(lines);顶层的译文、读音、作者只填逐字那一路没给的。
func (d pluginLyricsDecoder) payload(fields map[string]json.RawMessage) *LyricsPayload {
	p := &LyricsPayload{}
	timelineUnusable := false
	if words, ok := pluginJSONObject(fields["words"]); ok {
		format, _ := pluginJSONString(words["format"])
		switch format {
		case pluginWordsTTML:
			d.fromTTML(p, pluginLyricsText(words["text"]))
		case pluginWordsLRCA2:
			if text := pluginLyricsText(words["text"]); text != "" {
				yrc := enhancedLRCToYRC(text)
				if lines := yrcToLineLRC(yrc); isTimedLRC(lines) {
					p.Lines, p.YRC = lines, yrc
				}
			}
		case pluginWordsTimeline:
			ttml := pluginTimelineTTML(words)
			d.fromTTML(p, ttml)
			timelineUnusable = ttml == ""
		}
	}
	if p.Lines == "" {
		if lines := pluginLyricsText(fields["lines"]); isTimedLRC(lines) {
			p.Lines = lines
		}
	}
	p.Plain = strings.TrimSpace(pluginLyricsText(fields["plain"]))
	p.Unusable = timelineUnusable && p.Lines == "" && p.Plain == ""
	if tr, ok := pluginJSONObject(fields["translation"]); ok && p.Translation == "" {
		lang, okLang := pluginJSONString(tr["lang"])
		if lrc := pluginLyricsText(tr["lrc"]); okLang && lrc != "" {
			p.Translation, p.TranslationLang = lrc, strings.TrimSpace(lang)
		}
	}
	if roma, ok := pluginJSONObject(fields["romanization"]); ok && p.Romanization == "" {
		p.Romanization = pluginLyricsText(roma["lrc"])
	}
	p.Instrumental, _ = pluginJSONBool(fields["instrumental"])
	p.NoLyrics, _ = pluginJSONBool(fields["noLyrics"])
	var writers []string
	if len(fields["songwriters"]) > 0 && json.Unmarshal(fields["songwriters"], &writers) == nil && len(p.Songwriters) == 0 {
		p.Songwriters = ttmlSongwriters(writers)
	}
	if page, ok := pluginJSONString(fields["pageURL"]); ok {
		p.PageURL = pluginDeclaredLink(d.hosts, page)
	}
	if cover, ok := pluginJSONString(fields["coverURL"]); ok {
		p.CoverURL = pluginDeclaredLink(d.hosts, cover)
	}
	if name, ok := pluginJSONString(fields["canonicalArtist"]); ok {
		p.CanonicalArtist = pluginPlainName(name)
	}
	return p
}

// fromTTML 把一份 TTML 解析成整行、逐字、译文、读音、背景人声、作者,填进 p。解析不了、或者出来的正文不是带时间轴的
// 歌词时什么都不填。
func (d pluginLyricsDecoder) fromTTML(p *LyricsPayload, ttml string) {
	if ttml == "" {
		return
	}
	parsed, ok := parseAMLLTTMLFor(ttml, d.target)
	if !ok || !isTimedLRC(parsed.lrc) {
		return
	}
	p.Lines, p.YRC, p.Background = parsed.lrc, parsed.yrc, parsed.bg
	p.Translation, p.TranslationLang, p.Romanization = parsed.tr, parsed.trLang, parsed.roma
	p.Songwriters = parsed.songwriters
}

// pluginTimelineSegment:timeline 里的一个词或一段背景人声。
type pluginTimelineSegment struct {
	start, end int
	text       string
}

// pluginTimelineSpan 读 start / end:都要是不小于 0 的整数毫秒,end 不小于 start。
func pluginTimelineSpan(fields map[string]json.RawMessage) (start, end int, ok bool) {
	s, okStart := pluginJSONNumber(fields["start"])
	e, okEnd := pluginJSONNumber(fields["end"])
	if !okStart || !okEnd || s < 0 || e < s || s != math.Trunc(s) || e != math.Trunc(e) || e > math.MaxInt32 {
		return 0, 0, false
	}
	return int(s), int(e), true
}

// pluginTimelineSegments 读一行的 words 或 background。没给时 given 为 false;给了但不合规(不是数组、是空的、某一段的
// 起止或文字不对、超出所在行的起止 pluginTimelineWordSlackMs 以上)时 ok 为 false。
func pluginTimelineSegments(raw json.RawMessage, lineStart, lineEnd int) (segs []pluginTimelineSegment, given, ok bool) {
	if len(raw) == 0 || string(raw) == "null" {
		return nil, false, true
	}
	var list []json.RawMessage
	if raw[0] != '[' || json.Unmarshal(raw, &list) != nil || len(list) == 0 {
		return nil, true, false
	}
	for _, item := range list {
		fields, isObj := pluginJSONObject(item)
		if !isObj {
			return nil, true, false
		}
		start, end, okSpan := pluginTimelineSpan(fields)
		text, okText := pluginJSONString(fields["text"])
		if !okSpan || !okText || start < lineStart-pluginTimelineWordSlackMs || end > lineEnd+pluginTimelineWordSlackMs {
			return nil, true, false
		}
		segs = append(segs, pluginTimelineSegment{start, end, text})
	}
	return segs, true, true
}

// pluginTimelineTTML 把 timeline 格式的逐字歌词校验一遍,写成一份 TTML,交给跟 TTML 那一路同一个解析器:对唱声部、
// 背景人声、行内译文和读音出来的表示跟 TTML 的一样。一行都用不了时返回空串。行的规矩:
//   - start / end 是整数毫秒、end 不小于 start,行按 start 升序;不合规、没按顺序的行不要;
//   - 既没有 text 也没有 words 的行不要;
//   - words 不合规时丢掉这一行的逐字,有 text 的留整行、没有的整行不要;background 不合规时只丢背景人声。
func pluginTimelineTTML(words map[string]json.RawMessage) string {
	var lines []json.RawMessage
	if len(words["lines"]) == 0 || words["lines"][0] != '[' || json.Unmarshal(words["lines"], &lines) != nil || len(lines) > pluginMaxTimelineLines {
		return ""
	}
	lang, _ := pluginJSONString(words["translationLang"])
	var body bytes.Buffer
	var agents []string
	esc := func(s string) string {
		var b bytes.Buffer
		_ = xml.EscapeText(&b, []byte(s))
		return b.String()
	}
	clock := func(ms int) string { return fmt.Sprintf("%d.%03d", ms/1000, ms%1000) }
	lastStart, kept := -1, 0
	for _, raw := range lines {
		fields, isObj := pluginJSONObject(raw)
		if !isObj {
			continue
		}
		start, end, okSpan := pluginTimelineSpan(fields)
		if !okSpan || start < lastStart {
			continue
		}
		text, _ := pluginJSONString(fields["text"])
		segs, given, okWords := pluginTimelineSegments(fields["words"], start, end)
		if !okWords {
			segs, given = nil, false
		}
		if !given && strings.TrimSpace(text) == "" {
			continue
		}
		lastStart = start
		kept++
		fmt.Fprintf(&body, `<p begin="%s" end="%s"`, clock(start), clock(end))
		if agent, ok := pluginJSONString(fields["agent"]); ok && strings.TrimSpace(agent) != "" {
			if !slices.Contains(agents, agent) {
				agents = append(agents, agent)
			}
			fmt.Fprintf(&body, ` ttm:agent="v%d"`, slices.Index(agents, agent)+1)
		}
		body.WriteString(">")
		if given {
			for _, w := range segs {
				fmt.Fprintf(&body, `<span begin="%s" end="%s">%s</span>`, clock(w.start), clock(w.end), esc(w.text))
			}
		} else {
			body.WriteString(esc(text))
		}
		if bg, bgGiven, okBG := pluginTimelineSegments(fields["background"], start, end); bgGiven && okBG {
			body.WriteString(`<span ttm:role="x-bg">`)
			for _, w := range bg {
				fmt.Fprintf(&body, `<span begin="%s" end="%s">%s</span>`, clock(w.start), clock(w.end), esc(w.text))
			}
			body.WriteString(`</span>`)
		}
		if tr, ok := pluginJSONString(fields["translation"]); ok && strings.TrimSpace(tr) != "" {
			fmt.Fprintf(&body, `<span ttm:role="x-translation" xml:lang="%s">%s</span>`, esc(lang), esc(tr))
		}
		if roma, ok := pluginJSONString(fields["romanization"]); ok && strings.TrimSpace(roma) != "" {
			fmt.Fprintf(&body, `<span ttm:role="x-roman">%s</span>`, esc(roma))
		}
		body.WriteString("</p>")
	}
	if kept == 0 {
		return ""
	}
	var doc bytes.Buffer
	doc.WriteString(`<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><head><metadata>`)
	for i := range agents {
		fmt.Fprintf(&doc, `<ttm:agent type="person" xml:id="v%d"/>`, i+1)
	}
	doc.WriteString(`</metadata></head><body><div>`)
	doc.Write(body.Bytes())
	doc.WriteString(`</div></body></tt>`)
	return doc.String()
}

// pluginItemForFetch:lyrics/getLyrics 的 item 参数,就是搜索结果里那一条去掉 lyrics 之后的原文。
func pluginItemForFetch(item TrackItem) json.RawMessage {
	if raw, ok := item.Opaque.(json.RawMessage); ok {
		return raw
	}
	return json.RawMessage("{}")
}
