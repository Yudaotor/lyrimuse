package main

import (
	"encoding/json"
	"fmt"
	"reflect"
	"strings"
	"testing"
)

func lyricsDecoder(t *testing.T) pluginLyricsDecoder {
	t.Helper()
	return pluginLyricsDecoder{hosts: rpcTestManifest(t, nil).Hosts, target: "zh"}
}

const pluginTimedLRC = "[00:01.00]one\n[00:02.00]two\n[00:03.00]three"

// lyrics/search 的 result 怎么变成条目:必填的三栏缺了、类型不对的条目丢掉,可选字段类型不对的当没给,协议里没有的
// 字段留在原文里带回 getLyrics;只收前 50 条;单条(不算 lyrics)超过 65536 字节的丢掉。
func TestPluginLyricsItems(t *testing.T) {
	d := lyricsDecoder(t)
	for _, result := range []string{`null`, `[]`, `"items"`, `{}`, `{"items":null}`, `{"items":{}}`, `{"items":"none"}`, `{"tracks":[]}`, `{"items":[1,2`} {
		if items, ok := d.items(json.RawMessage(result)); ok || items != nil {
			t.Errorf("result %s 里没有 items 数组,不该算合规", result)
		}
	}
	if items, ok := d.items(json.RawMessage(`{"items":[],"extra":1}`)); !ok || len(items) != 0 {
		t.Errorf("空的 items 是合规的「没搜到」:%v %v", items, ok)
	}

	yes, no := true, false
	for name, tc := range map[string]struct {
		raw  string
		want *TrackItem
	}{
		"各栏齐全": {`{"id":"7","title":"Song","artist":"Band","album":"LP","durationSecs":201.5,"isrc":"USABC2600001","language":"yue","hasSynced":true}`,
			&TrackItem{ID: "7", Title: "Song", Artist: "Band", Album: "LP", DurationSecs: 201.5, ISRC: "USABC2600001", Language: songLanguageCantonese, HasSynced: &yes}},
		"只有必填的":             {`{"id":"7","title":"Song","artist":"Band"}`, &TrackItem{ID: "7", Title: "Song", Artist: "Band"}},
		"歌手是空串也收":           {`{"id":"7","title":"Song","artist":""}`, &TrackItem{ID: "7", Title: "Song"}},
		"hasSynced 是 false": {`{"id":"7","title":"Song","artist":"Band","hasSynced":false}`, &TrackItem{ID: "7", Title: "Song", Artist: "Band", HasSynced: &no}},
		"可选字段类型不对当没给": {`{"id":"7","title":"Song","artist":"Band","album":9,"durationSecs":"201","isrc":["x"],"language":7,"hasSynced":"yes","lyrics":"text"}`,
			&TrackItem{ID: "7", Title: "Song", Artist: "Band"}},
		"时长不是正数当没给":  {`{"id":"7","title":"Song","artist":"Band","durationSecs":-3}`, &TrackItem{ID: "7", Title: "Song", Artist: "Band"}},
		"时长是 0 当没给":  {`{"id":"7","title":"Song","artist":"Band","durationSecs":0}`, &TrackItem{ID: "7", Title: "Song", Artist: "Band"}},
		"不认识的语种不参与":  {`{"id":"7","title":"Song","artist":"Band","language":"en"}`, &TrackItem{ID: "7", Title: "Song", Artist: "Band"}},
		"没有 id":      {`{"title":"Song","artist":"Band"}`, nil},
		"id 是数字":     {`{"id":7,"title":"Song","artist":"Band"}`, nil},
		"id 是空串":     {`{"id":"","title":"Song","artist":"Band"}`, nil},
		"没有歌名":       {`{"id":"7","artist":"Band"}`, nil},
		"歌名是空串":      {`{"id":"7","title":"","artist":"Band"}`, nil},
		"歌名是 null":   {`{"id":"7","title":null,"artist":"Band"}`, nil},
		"没有歌手":       {`{"id":"7","title":"Song"}`, nil},
		"歌手是数组":      {`{"id":"7","title":"Song","artist":["Band"]}`, nil},
		"不是对象":       {`"7"`, nil},
		"是数组":        {`["7","Song","Band"]`, nil},
		"是 null":     {`null`, nil},
		"单条超过 65536": {`{"id":"7","title":"Song","artist":"Band","blob":"` + strings.Repeat("x", pluginMaxItemBytes) + `"}`, nil},
	} {
		items, ok := d.items(json.RawMessage(`{"items":[` + tc.raw + `]}`))
		switch {
		case !ok:
			t.Errorf("%s:整个 result 不该作废", name)
		case tc.want == nil:
			if len(items) != 0 {
				t.Errorf("%s:该丢掉,得到 %+v", name, items)
			}
		case len(items) != 1:
			t.Errorf("%s:该收下,得到 %+v", name, items)
		default:
			got := items[0]
			got.Opaque = nil
			if !reflect.DeepEqual(got, *tc.want) {
				t.Errorf("%s:得到 %+v,期望 %+v", name, got, *tc.want)
			}
		}
	}

	// 原文:去掉 lyrics,别的字段(包括协议里没有的)原样带回;lyrics 再大也不算进单条的上限。
	big := strings.Repeat("y", pluginMaxItemBytes)
	items, _ := d.items(json.RawMessage(`{"items":[{"id":"7","title":"Song","artist":"Band","token":{"a":[1,null]},"lyrics":{"plain":"` + big + `"}}]}`))
	if len(items) != 1 || items[0].Lyrics == nil || items[0].Lyrics.Plain != big {
		t.Fatalf("自带歌词的条目该收下、歌词该读出来:%d 条", len(items))
	}
	if got := string(pluginItemForFetch(items[0])); got != `{"artist":"Band","id":"7","title":"Song","token":{"a":[1,null]}}` {
		t.Errorf("带回 getLyrics 的原文:%s", got)
	}
	if got := string(pluginItemForFetch(TrackItem{ID: "handmade"})); got != `{}` {
		t.Errorf("不是搜出来的条目带回空对象:%s", got)
	}
	// 正好卡在上限的收下。
	pad := pluginMaxItemBytes - len(`{"artist":"Band","blob":"","id":"7","title":"Song"}`)
	if items, _ := d.items(json.RawMessage(`{"items":[{"id":"7","title":"Song","artist":"Band","blob":"` + strings.Repeat("x", pad) + `"}]}`)); len(items) != 1 {
		t.Error("序列化后正好 65536 字节的条目该收下")
	}
	if items, _ := d.items(json.RawMessage(`{"items":[{"id":"7","title":"Song","artist":"Band","blob":"` + strings.Repeat("x", pad+1) + `"}]}`)); len(items) != 0 {
		t.Error("序列化后 65537 字节的条目该丢掉")
	}

	// 只看前 50 条:里面不合规的丢掉也不拿后面的补。
	var list []string
	for i := range 60 {
		if i == 3 {
			list = append(list, `{"title":"no id"}`)
			continue
		}
		list = append(list, fmt.Sprintf(`{"id":"%d","title":"Song","artist":"Band"}`, i))
	}
	items, _ = d.items(json.RawMessage(`{"items":[` + strings.Join(list, ",") + `]}`))
	if len(items) != pluginMaxItems-1 || items[0].ID != "0" || items[3].ID != "4" || items[len(items)-1].ID != "49" {
		t.Errorf("60 条里只看前 50 条(其中 1 条不合规):收了 %d 条,最后一条 %s", len(items), items[len(items)-1].ID)
	}
}

// 条目的 language 只折成引擎做语种版本判决认的两个取值。
func TestPluginSongLanguage(t *testing.T) {
	for tag, want := range map[string]string{
		"cmn": songLanguageMandarin, "zh-cmn": songLanguageMandarin, "zh-Hans": songLanguageMandarin, " CMN ": songLanguageMandarin,
		"yue": songLanguageCantonese, "zh-yue": songLanguageCantonese, "ZH-YUE": songLanguageCantonese,
		"zh": "", "zh-Hant": "", "zh-HK": "", "en": "", "ja": "", "": "", "cmn-Hans": "", "yue-HK": "",
	} {
		if got := pluginSongLanguage(tag); got != want {
			t.Errorf("language %q 折成 %q,期望 %q", tag, got, want)
		}
	}
}

// lyrics/getLyrics 的 result:没有 lyrics 对象就不合规。
func TestPluginLyricsResultShape(t *testing.T) {
	d := lyricsDecoder(t)
	for _, result := range []string{`null`, `[]`, `{}`, `{"lyrics":null}`, `{"lyrics":"[00:01.00]one"}`, `{"lyrics":[]}`, `{"lines":"[00:01.00]one"}`} {
		if payload, ok := d.lyrics(json.RawMessage(result)); ok || payload != nil {
			t.Errorf("result %s 里没有 lyrics 对象,不该算合规", result)
		}
	}
	payload, ok := d.lyrics(json.RawMessage(`{"lyrics":{},"extra":true}`))
	if !ok || !reflect.DeepEqual(payload, &LyricsPayload{}) {
		t.Errorf("空的 lyrics 对象合规、什么都没有:%+v %v", payload, ok)
	}
}

// lyricsJSON:s 写成 JSON 字符串。
func lyricsJSON(s string) string { return string(mustJSON(s)) }

func lyricsPayload(t *testing.T, fields string) *LyricsPayload {
	t.Helper()
	payload, ok := lyricsDecoder(t).lyrics(json.RawMessage(`{"lyrics":` + fields + `}`))
	if !ok {
		t.Fatalf("lyrics 对象该合规:%s", fields)
	}
	return payload
}

// LyricsResult 逐栏校验:某一栏类型不对、太大、不是带时间轴的歌词就不要这一栏,别的栏照用。
func TestPluginLyricsPayloadFields(t *testing.T) {
	timed := lyricsJSON(pluginTimedLRC)
	for name, tc := range map[string]struct {
		fields string
		want   LyricsPayload
	}{
		"逐行":             {`{"lines":` + timed + `}`, LyricsPayload{Lines: pluginTimedLRC}},
		"逐行不够 3 行带时间的":   {`{"lines":"[00:01.00]one\n[00:02.00]two"}`, LyricsPayload{}},
		"逐行没有时间戳":        {`{"lines":"one\ntwo\nthree\nfour"}`, LyricsPayload{}},
		"逐行不是字符串":        {`{"lines":["[00:01.00]one"]}`, LyricsPayload{}},
		"纯文本去掉两头空白":      {`{"plain":"\n  one\ntwo \n"}`, LyricsPayload{Plain: "one\ntwo"}},
		"纯文本只有空白":        {`{"plain":" \n\t "}`, LyricsPayload{}},
		"纯文本不是字符串":       {`{"plain":{"text":"one"}}`, LyricsPayload{}},
		"逐行和纯文本都有":       {`{"lines":` + timed + `,"plain":"one\ntwo\nthree"}`, LyricsPayload{Lines: pluginTimedLRC, Plain: "one\ntwo\nthree"}},
		"译文":             {`{"lines":` + timed + `,"translation":{"lang":" zh-Hant ","lrc":"[00:01.00]一"}}`, LyricsPayload{Lines: pluginTimedLRC, Translation: "[00:01.00]一", TranslationLang: "zh-Hant"}},
		"译文没标语言":         {`{"lines":` + timed + `,"translation":{"lrc":"[00:01.00]一"}}`, LyricsPayload{Lines: pluginTimedLRC}},
		"译文的语言不是字符串":     {`{"lines":` + timed + `,"translation":{"lang":1,"lrc":"[00:01.00]一"}}`, LyricsPayload{Lines: pluginTimedLRC}},
		"译文是空的":          {`{"lines":` + timed + `,"translation":{"lang":"zh","lrc":""}}`, LyricsPayload{Lines: pluginTimedLRC}},
		"译文不是对象":         {`{"lines":` + timed + `,"translation":"[00:01.00]一"}`, LyricsPayload{Lines: pluginTimedLRC}},
		"读音":             {`{"lines":` + timed + `,"romanization":{"lrc":"[00:01.00]wan"}}`, LyricsPayload{Lines: pluginTimedLRC, Romanization: "[00:01.00]wan"}},
		"读音不是对象":         {`{"lines":` + timed + `,"romanization":"[00:01.00]wan"}`, LyricsPayload{Lines: pluginTimedLRC}},
		"纯音乐":            {`{"instrumental":true}`, LyricsPayload{Instrumental: true}},
		"没有歌词":           {`{"noLyrics":true}`, LyricsPayload{NoLyrics: true}},
		"布尔栏不是布尔值":       {`{"instrumental":"true","noLyrics":1}`, LyricsPayload{}},
		"作者去重去空":         {`{"lines":` + timed + `,"songwriters":[" A ","B","A",""]}`, LyricsPayload{Lines: pluginTimedLRC, Songwriters: []string{"A", "B"}}},
		"作者不是字符串数组":      {`{"lines":` + timed + `,"songwriters":["A",1]}`, LyricsPayload{Lines: pluginTimedLRC}},
		"作者不是数组":         {`{"lines":` + timed + `,"songwriters":"A"}`, LyricsPayload{Lines: pluginTimedLRC}},
		"页面地址在白名单里":      {`{"lines":` + timed + `,"pageURL":"https://lyrics.example/song/7?x=1"}`, LyricsPayload{Lines: pluginTimedLRC, PageURL: "https://lyrics.example/song/7?x=1"}},
		"页面地址不在白名单里":     {`{"lines":` + timed + `,"pageURL":"https://other.example/song/7"}`, LyricsPayload{Lines: pluginTimedLRC}},
		"页面地址协议不对":       {`{"lines":` + timed + `,"pageURL":"http://lyrics.example/song/7"}`, LyricsPayload{Lines: pluginTimedLRC}},
		"页面地址是脚本":        {`{"lines":` + timed + `,"pageURL":"javascript:alert(1)"}`, LyricsPayload{Lines: pluginTimedLRC}},
		"页面地址不是字符串":      {`{"lines":` + timed + `,"pageURL":{"href":"https://lyrics.example/"}}`, LyricsPayload{Lines: pluginTimedLRC}},
		"逐字格式不认识时用逐行":    {`{"lines":` + timed + `,"words":{"format":"krc","text":"x"}}`, LyricsPayload{Lines: pluginTimedLRC}},
		"逐字不是对象时用逐行":     {`{"lines":` + timed + `,"words":"x"}`, LyricsPayload{Lines: pluginTimedLRC}},
		"逐字解析不了时用逐行":     {`{"lines":` + timed + `,"words":{"format":"ttml","text":"<tt>"}}`, LyricsPayload{Lines: pluginTimedLRC}},
		"时间轴一行都用不了":      {`{"words":{"format":"timeline","lines":[{"start":5,"end":1,"text":"x"}]}}`, LyricsPayload{Unusable: true}},
		"时间轴用不了但有纯文本":    {`{"plain":"one","words":{"format":"timeline","lines":[]}}`, LyricsPayload{Plain: "one"}},
		"时间轴用不了但有逐行":     {`{"lines":` + timed + `,"words":{"format":"timeline","lines":"x"}}`, LyricsPayload{Lines: pluginTimedLRC}},
		"TTML 解析不了不算用不了": {`{"words":{"format":"ttml","text":"not xml"}}`, LyricsPayload{}},
		"TTML 不够 3 行时用逐行": {`{"lines":` + timed + `,"words":{"format":"ttml","text":` +
			lyricsJSON(`<tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1.000" end="2.000">only</p></div></body></tt>`) + `}}`, LyricsPayload{Lines: pluginTimedLRC}},
	} {
		if got := lyricsPayload(t, tc.fields); !reflect.DeepEqual(*got, tc.want) {
			t.Errorf("%s:得到 %+v,期望 %+v", name, *got, tc.want)
		}
	}
	// 文本栏的上限。
	atLimit := strings.Repeat("a", pluginMaxTextBytes)
	if got := lyricsPayload(t, `{"plain":"`+atLimit+`"}`); got.Plain != atLimit {
		t.Error("正好 2097152 字节的纯文本该收下")
	}
	if got := lyricsPayload(t, `{"plain":"`+atLimit+`a"}`); got.Plain != "" {
		t.Error("超过 2097152 字节的纯文本不要")
	}
}

const pluginTestTTML = `<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:itunes="http://music.apple.com/lyric-ttml-internal">` +
	`<head><metadata><ttm:agent type="person" xml:id="v1"/><iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal"><songwriters><songwriter>Writer One</songwriter></songwriters></iTunesMetadata></metadata></head>` +
	`<body><div>` +
	`<p begin="1.000" end="2.000" ttm:agent="v1"><span begin="1.000" end="1.500">Hel</span><span begin="1.500" end="2.000">lo</span><span ttm:role="x-translation" xml:lang="ja">こんにちは</span><span ttm:role="x-translation" xml:lang="zh-Hans">你好</span><span ttm:role="x-roman">he lo</span></p>` +
	`<p begin="3.000" end="4.000" ttm:agent="v1"><span begin="3.000" end="4.000">again</span><span ttm:role="x-bg"><span begin="3.200" end="3.800">(ooh)</span></span></p>` +
	`<p begin="5.000" end="6.000" ttm:agent="v1"><span begin="5.000" end="6.000">bye</span></p>` +
	`</div></body></tt>`

// 逐字的三种格式都落到同一套表示:整行、逐字、背景人声、行内的译文和读音、作者;逐字给出的优先,顶层的只填它没给的。
func TestPluginLyricsWordFormats(t *testing.T) {
	want := LyricsPayload{
		Lines: "[00:01.00]Hello\n[00:03.00]again\n[00:05.00]bye\n", YRC: "[1000,1000](1000,500,0)Hel(1500,500,0)lo\n[3000,1000](3000,1000,0)again\n[5000,1000](5000,1000,0)bye\n",
		Background:  "[3000,1000](3200,600,0)(ooh)\n",
		Translation: "[00:01.00]你好\n", TranslationLang: "zh", Romanization: "[00:01.00]he lo\n",
	}
	ttml := lyricsPayload(t, `{"words":{"format":"ttml","text":`+lyricsJSON(pluginTestTTML)+`},"lines":"[00:09.00]ignored\n[00:10.00]ignored\n[00:11.00]ignored",`+
		`"translation":{"lang":"ja","lrc":"[00:01.00]ignored"},"romanization":{"lrc":"[00:01.00]ignored"},"songwriters":["Ignored"]}`)
	wantTTML := want
	wantTTML.Songwriters = []string{"Writer One"}
	if !reflect.DeepEqual(*ttml, wantTTML) {
		t.Errorf("TTML:得到\n%+v\n期望\n%+v", *ttml, wantTTML)
	}

	timeline := lyricsPayload(t, `{"words":{"format":"timeline","translationLang":"zh-Hans","lines":[`+
		`{"start":1000,"end":2000,"text":"Hello","words":[{"start":1000,"end":1500,"text":"Hel"},{"start":1500,"end":2000,"text":"lo"}],"translation":"你好","romanization":"he lo"},`+
		`{"start":3000,"end":4000,"words":[{"start":3000,"end":4000,"text":"again"}],"background":[{"start":3200,"end":3800,"text":"(ooh)"}]},`+
		`{"start":5000,"end":6000,"text":"bye"}]},"songwriters":["Top Writer"],"romanization":{"lrc":"[00:01.00]ignored"}}`)
	// 第三行只给了整行、没给逐字:逐字轨里没有它。
	wantTimeline := want
	wantTimeline.YRC = "[1000,1000](1000,500,0)Hel(1500,500,0)lo\n[3000,1000](3000,1000,0)again\n"
	wantTimeline.Songwriters = []string{"Top Writer"}
	if !reflect.DeepEqual(*timeline, wantTimeline) {
		t.Errorf("timeline:得到\n%+v\n期望\n%+v", *timeline, wantTimeline)
	}

	a2 := lyricsPayload(t, `{"words":{"format":"lrc-a2","text":"[00:01.00]<00:01.00>Hel<00:01.50>lo<00:02.00>\n[00:03.00]<00:03.00>again<00:04.00>\n[00:05.00]<00:05.00>bye<00:06.00>"},`+
		`"translation":{"lang":"zh","lrc":"[00:01.00]你好"},"romanization":{"lrc":"[00:01.00]he lo"},"songwriters":["Top Writer"]}`)
	wantA2 := LyricsPayload{
		Lines: "[00:01.00]Hello\n[00:03.00]again\n[00:05.00]bye", YRC: strings.TrimSuffix(want.YRC, "\n"),
		Translation: "[00:01.00]你好", TranslationLang: "zh", Romanization: "[00:01.00]he lo", Songwriters: []string{"Top Writer"},
	}
	if !reflect.DeepEqual(*a2, wantA2) {
		t.Errorf("lrc-a2:得到\n%+v\n期望\n%+v", *a2, wantA2)
	}
	// 增强 LRC 不够 3 行带时间的:不要,退到逐行。
	short := lyricsPayload(t, `{"words":{"format":"lrc-a2","text":"[00:01.00]<00:01.00>Hel<00:01.50>lo<00:02.00>"},"lines":`+lyricsJSON(pluginTimedLRC)+`}`)
	if short.Lines != pluginTimedLRC || short.YRC != "" {
		t.Errorf("增强 LRC 用不了时退到逐行:%+v", *short)
	}
}

// timeline 的行怎么校验:见 pluginTimelineTTML 的注释。
func TestPluginTimelineTTML(t *testing.T) {
	head := `<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><head><metadata>`
	wrap := func(agents, body string) string {
		return head + agents + `</metadata></head><body><div>` + body + `</div></body></tt>`
	}
	timeline := func(lines string) string {
		words, _ := pluginJSONObject(json.RawMessage(`{"translationLang":"zh-Hans","lines":` + lines + `}`))
		return pluginTimelineTTML(words)
	}
	for name, tc := range map[string]struct{ lines, want string }{
		"整行": {`[{"start":1000,"end":2500,"text":"a <b> & c"}]`, wrap("", `<p begin="1.000" end="2.500">a &lt;b&gt; &amp; c</p>`)},
		"逐字、对唱、背景人声、译文、读音": {`[{"start":61001,"end":62000,"agent":"lead","text":"ignored when words are given","words":[{"start":61001,"end":61500,"text":"Hel"},{"start":61500,"end":62000,"text":"lo "}],` +
			`"background":[{"start":61100,"end":61900,"text":"ooh"}],"translation":"你好","romanization":"he lo"},` +
			`{"start":63000,"end":64000,"agent":"guest","text":"two"},{"start":65000,"end":66000,"agent":"lead","text":"three"},{"start":67000,"end":68000,"agent":" ","text":"four"}]`,
			wrap(`<ttm:agent type="person" xml:id="v1"/><ttm:agent type="person" xml:id="v2"/>`,
				`<p begin="61.001" end="62.000" ttm:agent="v1"><span begin="61.001" end="61.500">Hel</span><span begin="61.500" end="62.000">lo </span>`+
					`<span ttm:role="x-bg"><span begin="61.100" end="61.900">ooh</span></span><span ttm:role="x-translation" xml:lang="zh-Hans">你好</span><span ttm:role="x-roman">he lo</span></p>`+
					`<p begin="63.000" end="64.000" ttm:agent="v2">two</p><p begin="65.000" end="66.000" ttm:agent="v1">three</p><p begin="67.000" end="68.000">four</p>`)},
		"起点是负数的行不要": {`[{"start":-1,"end":1000,"text":"x"},{"start":1000,"end":2000,"text":"kept"}]`, wrap("", `<p begin="1.000" end="2.000">kept</p>`)},
		"起止不合规的行不要": {`[{"start":1000,"end":2000,"text":"kept"},{"start":"3000","end":4000,"text":"x"},{"start":3000,"text":"x"},{"start":-1,"end":4000,"text":"x"},` +
			`{"start":3000.5,"end":4000,"text":"x"},{"start":3000,"end":4000.5,"text":"x"},{"start":4000,"end":3999,"text":"x"},{"start":3000,"end":3000000000,"text":"x"},"x",null,[],` +
			`{"start":3000,"end":3000,"text":"zero length is fine"}]`,
			wrap("", `<p begin="1.000" end="2.000">kept</p><p begin="3.000" end="3.000">zero length is fine</p>`)},
		"没按起点升序的行不要": {`[{"start":3000,"end":4000,"text":"a"},{"start":2999,"end":5000,"text":"x"},{"start":3000,"end":5000,"text":"same start is fine"},{"start":9000,"end":9500,"text":"b"},{"start":8000,"end":8500,"text":"x"}]`,
			wrap("", `<p begin="3.000" end="4.000">a</p><p begin="3.000" end="5.000">same start is fine</p><p begin="9.000" end="9.500">b</p>`)},
		"没有文字的行不要": {`[{"start":1000,"end":2000},{"start":1000,"end":2000,"text":"  "},{"start":1000,"end":2000,"text":7},{"start":1000,"end":2000,"text":"kept"}]`,
			wrap("", `<p begin="1.000" end="2.000">kept</p>`)},
		"逐字不合规时退到整行、没有整行就不要": {`[{"start":1000,"end":2000,"text":"one","words":[]},{"start":2000,"end":3000,"text":"two","words":{"start":2000}},` +
			`{"start":3000,"end":4000,"text":"three","words":[{"start":3000,"end":4051,"text":"late"}]},{"start":4000,"end":5000,"text":"four","words":[{"start":3949,"end":5000,"text":"early"}]},` +
			`{"start":5000,"end":6000,"text":"five","words":[{"start":5000,"end":5500,"text":7}]},{"start":6000,"end":7000,"text":"six","words":[{"start":6500,"end":6400,"text":"x"}]},` +
			`{"start":7000,"end":8000,"text":"seven","words":["x"]},{"start":8000,"end":9000,"words":[]},{"start":8000,"end":9000,"words":[{"start":1,"end":2,"text":"x"}]}]`,
			wrap("", `<p begin="1.000" end="2.000">one</p><p begin="2.000" end="3.000">two</p><p begin="3.000" end="4.000">three</p><p begin="4.000" end="5.000">four</p>`+
				`<p begin="5.000" end="6.000">five</p><p begin="6.000" end="7.000">six</p><p begin="7.000" end="8.000">seven</p>`)},
		"词超出所在行 50 毫秒以内照收": {`[{"start":1000,"end":2000,"words":[{"start":950,"end":2050,"text":"w"}]}]`,
			wrap("", `<p begin="1.000" end="2.000"><span begin="0.950" end="2.050">w</span></p>`)},
		"背景人声不合规时只丢背景人声": {`[{"start":1000,"end":2000,"text":"one","background":[]},{"start":2000,"end":3000,"text":"two","background":[{"start":2000,"end":3051,"text":"x"}]},` +
			`{"start":3000,"end":4000,"text":"three","background":null}]`,
			wrap("", `<p begin="1.000" end="2.000">one</p><p begin="2.000" end="3.000">two</p><p begin="3.000" end="4.000">three</p>`)},
		"译文和读音不是字符串、是空白的不带": {`[{"start":1000,"end":2000,"text":"one","translation":7,"romanization":" "},{"start":2000,"end":3000,"text":"two","translation":" ","romanization":["x"]}]`,
			wrap("", `<p begin="1.000" end="2.000">one</p><p begin="2.000" end="3.000">two</p>`)},
		"一行都用不了": {`[{"start":2,"end":1,"text":"x"},{"start":1,"end":2}]`, ""},
		"空的":     {`[]`, ""},
		"不是数组":   {`{"0":{"start":1,"end":2,"text":"x"}}`, ""},
		"是 null": {`null`, ""},
	} {
		if got := timeline(tc.lines); got != tc.want {
			t.Errorf("%s:得到\n%s\n期望\n%s", name, got, tc.want)
		}
	}
	if got := pluginTimelineTTML(map[string]json.RawMessage{}); got != "" {
		t.Errorf("没有 lines:%s", got)
	}
	// 行数上限。
	many := func(n int) string {
		lines := make([]string, n)
		for i := range lines {
			lines[i] = fmt.Sprintf(`{"start":%d,"end":%d,"text":"x"}`, i*10, i*10+5)
		}
		return "[" + strings.Join(lines, ",") + "]"
	}
	if got := timeline(many(pluginMaxTimelineLines)); strings.Count(got, "<p ") != pluginMaxTimelineLines {
		t.Errorf("正好 %d 行该收下", pluginMaxTimelineLines)
	}
	if got := timeline(many(pluginMaxTimelineLines + 1)); got != "" {
		t.Errorf("超过 %d 行整份不要", pluginMaxTimelineLines)
	}
	// 没标译文语言时不写出不合规的 XML。
	words, _ := pluginJSONObject(json.RawMessage(`{"lines":[{"start":1000,"end":2000,"text":"one","translation":"一"},{"start":2000,"end":3000,"text":"two"},{"start":3000,"end":4000,"text":"three"}]}`))
	if parsed, ok := parseAMLLTTMLFor(pluginTimelineTTML(words), "zh"); !ok || parsed.tr != "[00:01.00]一\n" || parsed.lrc != "[00:01.00]one\n[00:02.00]two\n[00:03.00]three\n" {
		t.Errorf("没标译文语言的 timeline 也解析得出来:%+v %v", parsed, ok)
	}
}

// JSON 小工具只认它名字里说的那一种类型。
func TestPluginJSONHelpers(t *testing.T) {
	for _, raw := range []string{``, `null`, `1`, `true`, `[]`, `{}`, `"unterminated`} {
		if _, ok := pluginJSONString(json.RawMessage(raw)); ok {
			t.Errorf("%s 不是字符串", raw)
		}
	}
	if s, ok := pluginJSONString(json.RawMessage(`"aé\n"`)); !ok || s != "aé\n" {
		t.Errorf("字符串:%q %v", s, ok)
	}
	for _, raw := range []string{``, `null`, `"1"`, `true`, `[1]`, `{}`, `1e999`, `-`} {
		if _, ok := pluginJSONNumber(json.RawMessage(raw)); ok {
			t.Errorf("%s 不是有限的数字", raw)
		}
	}
	for raw, want := range map[string]float64{`0`: 0, `-1.5`: -1.5, `2e3`: 2000} {
		if n, ok := pluginJSONNumber(json.RawMessage(raw)); !ok || n != want {
			t.Errorf("数字 %s:%v %v", raw, n, ok)
		}
	}
	for raw, want := range map[string][2]bool{`true`: {true, true}, `false`: {false, true}, `1`: {false, false}, `"true"`: {false, false}, `null`: {false, false}, ``: {false, false}} {
		if v, ok := pluginJSONBool(json.RawMessage(raw)); v != want[0] || ok != want[1] {
			t.Errorf("布尔值 %s:%v %v", raw, v, ok)
		}
	}
	for _, raw := range []string{``, `null`, `[]`, `"{}"`, `1`, `{"a":`} {
		if _, ok := pluginJSONObject(json.RawMessage(raw)); ok {
			t.Errorf("%s 不是对象", raw)
		}
	}
	if obj, ok := pluginJSONObject(json.RawMessage(`{"a":1,"b":null}`)); !ok || string(obj["a"]) != "1" || string(obj["b"]) != "null" || len(obj) != 2 {
		t.Errorf("对象:%v %v", obj, ok)
	}
}
