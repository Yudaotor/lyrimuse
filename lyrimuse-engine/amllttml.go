package main

import (
	"context"
	"encoding/xml"
	"fmt"
	"io"
	"log"
	"net/http"
	neturl "net/url"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
)

// amll-ttml-db 歌词源。
//
// 它是社区维护的 Apple Music 风格 TTML 歌词库(CC0、免登录、raw 直取),跟其余源
// 最大的不同是**歌词格式本身能携带结构化信息**:
//
//	<ttm:agent type="person" xml:id="v1"/>      —— 演唱者在 head 里声明
//	<p begin="00:26.510" ttm:agent="v1">        —— 每一行明确归属
//	  <span begin="00:26.510" end="00:26.740">没</span>   —— 逐字
//	  <span ttm:role="x-translation" xml:lang="zh-CN">…</span>  —— 内嵌译文
//	  <span ttm:role="x-roman">…</span>                          —— 内嵌罗马音(整行一段,不带时间)
//
// LRC / Enhanced LRC(A2) / 网易云 YRC / QQ QRC 四种格式在**规范层面**都装不下演唱者
// 信息(AMLL 官方格式对照表里 "Native background/duet" 一列只有 TTML 和 .lys 是 Yes),
// 所以其余源的对唱标注全是歌词上传者用行首前缀夹带的民间写法。这个源是唯一能拿到
// 真·结构化对唱的路子。
//
// 覆盖率有限:实测对用户 439 首曲库严格命中 **17 首(3.9%)** ——
// 口径是"歌名一字不差 + 只算 ncm/qq 两个平台"(只有这两个平台的音乐 ID 我们拿得到)。
// 别用"去掉括号后缀再比"的宽松口径去估这个数:那样会把《告白气球 (Live)》算成录音室版
// 的命中,而按 ID 直取时 Live 版有自己的 songID、amll 里并没有,实测就是 404。
//
// 库的重心也跟华语老歌不重合:索引里 HOYO-MiX(米哈游)841 条、Shawn Mendes/Camila
// Cabello 各 510、Taylor Swift 418、原子邦妮 395、GARNiDELiA 332 —— 游戏音乐 / V 家 /
// 欧美新流行为主,华语部分主要是周杰伦(176)和邓紫棋。用户库那 17 首里 11 首是周杰伦。
//
// 接它的理由是**命中那些歌的歌词质量**(逐字 + 内嵌译文 + 人工校对),不是对唱兼容率 ——
// 用户库里 15 首对唱歌它只有 3 首,而那 3 首现有解析已经能处理。
//
// 取用方式:按音乐 ID 取 raw 文件,取之前先查库的歌词索引(amllindex.go),索引里没有的 ID 不取;手上的 ID 都不在
// 索引里时,按 ISRC、按歌名歌手专辑在索引里找(见 amllLyric)。

const (
	amllRawBase = "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main"
	// amllRepoURL:同一个仓库在 GitHub 上的主页,跟 amllRawBase 一起改。来源处的链接指到这个仓库里(amllRepoFileURL,见 09 章决策 388)。
	amllRepoURL     = "https://github.com/amll-dev/amll-ttml-db"
	amllHTTPTimeout = 8 * time.Second
	// 背景人声(ttm:role="x-bg")单独成一轨(amllResult.bg),不并进主歌词:它跟主歌词时间轴重叠,
	// 并进去会让逐字填色同一时刻有两个词在亮。
	amllRoleBackground  = "x-bg"
	amllRoleTranslation = "x-translation"
	// amllRoleRoman:内嵌罗马音。它跟译文一样是整行附属内容,不能当成一个词并进正文。
	amllRoleRoman = "x-roman"
	// lyricsBGParserVersion:TTML 附属内容解析器的版本,1 起产出背景人声轨,2 起产出词曲作者名单。条目的
	// LyricsBGChecked 低于它、胜出源又是 amll / applemusic 时,播放到这首会重取一次那个源补这两样(见 bgbackfill.go)。
	lyricsBGParserVersion = 2
)

type amllResult struct {
	lrc, yrc, tr string
	// trLang:tr 的语言(amllTrLangTag 的写法:中文是 zh / zh-Hant,别的是主语言子标签)。TTML 没给译文标语言时为空。
	// 只有 parseAMLLTTMLFor 填。
	trLang string
	// roma:内嵌罗马音拼成的逐行 LRC,跟 lrc 同一套时间戳。
	roma string
	// bg:背景人声轨,YRC 语法。每行的行头是它所属主句的起止(跟 yrc 里那一行的行头相同,App 靠它把
	// 背景人声挂到主句下面),词带背景人声自己的时间。一行主句里的几段背景人声并成一行。
	bg string
	// platform:按调用方给的 ID 取到时,是那个 ID 的平台目录(am-lyrics / spotify-lyrics / ncm-lyrics / qq-lyrics)。
	// 候选借封面用(amllCandidateCover)。按 ISRC / 歌名在索引里找到的为空。
	platform string
	// ncmIDs / qqIDs / isrcs:head 里 <amll:meta> 登记的这份歌词那条录音的网易云 ID、QQ ID(songmid 与数字 ID
	// 两种写法都有)、ISRC(normalizeAMLLISRC 归一过)。只有 parseAMLLTTMLFor 填,借封面用(amllCandidateCover)。
	ncmIDs, qqIDs, isrcs []string
	// headTitles / headAlbums:head 里 <amll:meta> 登记的歌名、专辑(索引里的歌名、专辑也是从这里来的)。只有 parseAMLLTTMLFor 填,
	// 按网易云 / QQ 递来的 ID 取到时核对重录标记用(rerecordingMismatch)。
	headTitles, headAlbums []string
	// matchTitle / matchArtist / matchAlbum:按 ISRC / 歌名在索引里找到时,索引里这一份的歌名 / 歌手 / 专辑(候选拿它们
	// 去打分);按 ID 取到的为空。
	matchTitle, matchArtist, matchAlbum string
	// hasDuet:这份 TTML 里出现了两个及以上的非 group 演唱者。只进金标集样本(lyricsgolden_test.go),选源不看它。
	hasDuet bool
	// spatialOffsetSecs:Apple TTML 给空间音频版的歌词偏移(秒),没有时为 0。只有 applemusicParseTTML 填,
	// 见 applemusicspatial.go。
	spatialOffsetSecs float64
	// songwriters:head 里 <iTunesMetadata><songwriters> 的词曲作者名单(ttmlSongwriters 整理过),没有时为空。
	songwriters []string
	// pageURL:取回的那份 TTML 在仓库里的 GitHub 页面(amllRepoFileURL),候选的 source_url,显示时做成来源链接。
	// 只有 amllLyric 填。
	pageURL string
}

func (r amllResult) empty() bool { return r.lrc == "" && r.yrc == "" }

// rerecordingMismatch:head 登记的歌名、专辑跟本地一边带重录标记、一边不带(amllRerecordingMismatch,挑歌名、专辑的办法同索引查找)。
// 本地歌名不知道时不比。
func (r amllResult) rerecordingMismatch(title, album string) bool {
	if strings.TrimSpace(title) == "" {
		return false
	}
	e := amllIndexEntry{Titles: r.headTitles, Albums: r.headAlbums}
	t := e.acceptedTitle(title)
	if t == "" {
		t = strings.Join(e.Titles, " ")
	}
	a, _ := e.bestAlbum(album)
	return amllRerecordingMismatch(title, album, t, a)
}

// unpackAMLLResult 是 AMLL 的 CandidateAssembly.Unpack:把 amll 上排序要读的内容摊到公共栏上。歌名、歌手、专辑只有按
// ISRC / 歌名在索引里找到的才有,按曲目编号直取的为空(候选沿用查询的那一组,UnnamedIsQueryTrack)。
func unpackAMLLResult(r lyricSourceResult) lyricSourceResult {
	a := r.amll
	r.lyr, r.yrc, r.tr, r.trLang, r.roma, r.bg = a.lrc, a.yrc, a.tr, a.trLang, a.roma, a.bg
	r.matchTitle, r.matchArtist, r.matchAlbum = a.matchTitle, a.matchArtist, a.matchAlbum
	r.songwriters, r.sourceURL = a.songwriters, a.pageURL
	return r
}

// amllBorrowFromPeers 是 AMLL 的 CandidateAssembly.BorrowFromPeers:TTML 里没有封面和曲长,借同一条录音的那一家的
// (amllCandidateCover / amllCandidateDuration)。认的是 TTML 登记过编号的四家:网易云、QQ 按曲目编号,Apple Music、
// Deezer 按 ISRC。
func amllBorrowFromPeers(r lyricSourceResult, peers map[string]lyricSourceResult) peerBorrow {
	ne, qq, am, dz := peers[lyricSourceNetease].ne, peers[lyricSourceQQ], peers[lyricSourceAppleMusic], peers[lyricSourceDeezer]
	b := peerBorrow{cover: amllCandidateCover(r.amll, ne, qq, am, dz)}
	b.durationSecs, b.durationFrom = amllCandidateDuration(r.amll, ne, qq, am, dz)
	return b
}

// amllCandidateCover:amll 候选的封面。TTML 里没有图,借同一条录音的候选的,取下面第一张有的:
//   - 取回这份 TTML 的 ID 是网易云 / QQ 那一路递过来的(platform 为 ncm-lyrics / qq-lyrics),借那一家;
//   - head 登记的网易云 / QQ ID 里有那一路匹配到的曲目(QQ 的 songmid、数字 ID 两种写法都认),借那一家;
//   - head 登记的 ISRC 跟 Apple Music / Deezer 报的对得上,借那一家。
//
// 都对不上就空着:按歌名搜来的候选未必是同一条录音,别拿它的封面兜底(见 rankLyricSourceResults 里候选封面那段)。
func amllCandidateCover(r amllResult, ne neteaseInfo, qq, am, dz lyricSourceResult) string {
	switch {
	case r.platform == "ncm-lyrics" && ne.Cover != "":
		return ne.Cover
	case r.platform == "qq-lyrics" && qq.matchCover != "":
		return qq.matchCover
	case ne.Cover != "" && ne.SongID > 0 && slices.Contains(r.ncmIDs, strconv.FormatInt(ne.SongID, 10)):
		return ne.Cover
	case qq.matchCover != "" && slices.ContainsFunc(qq.trackIDs, func(id string) bool { return slices.Contains(r.qqIDs, id) }):
		return qq.matchCover
	}
	for _, s := range []lyricSourceResult{am, dz} {
		if s.matchCover != "" && slices.Contains(r.isrcs, normalizeAMLLISRC(s.isrc)) {
			return s.matchCover
		}
	}
	return ""
}

// amllCandidateDuration:amll 候选借来显示的曲长和出处(源名)。TTML 的 <body dur> 是末句结束的时间、不是曲长,索引里
// 也没有时长,所以借同一条录音的那一家报的,认法和先后同 amllCandidateCover。只给「搜索候选歌词」显示,不参与打分。
// 都对不上时是 0 和空串。
func amllCandidateDuration(r amllResult, ne neteaseInfo, qq, am, dz lyricSourceResult) (float64, string) {
	switch {
	case r.platform == "ncm-lyrics" && ne.DurationSecs > 0:
		return ne.DurationSecs, "netease"
	case r.platform == "qq-lyrics" && qq.srcDur > 0:
		return qq.srcDur, "qq"
	case ne.DurationSecs > 0 && ne.SongID > 0 && slices.Contains(r.ncmIDs, strconv.FormatInt(ne.SongID, 10)):
		return ne.DurationSecs, "netease"
	case qq.srcDur > 0 && slices.ContainsFunc(qq.trackIDs, func(id string) bool { return slices.Contains(r.qqIDs, id) }):
		return qq.srcDur, "qq"
	}
	for _, s := range []struct {
		name string
		res  lyricSourceResult
	}{{"applemusic", am}, {"deezer", dz}} {
		if s.res.srcDur > 0 && slices.Contains(r.isrcs, normalizeAMLLISRC(s.res.isrc)) {
			return s.res.srcDur, s.name
		}
	}
	return 0, ""
}

// ---- TTML 结构 ----
//
// 命名空间:ttm = http://www.w3.org/ns/ttml#metadata, xml = XML 内建。
// Go 的 encoding/xml 用 "命名空间URI 局部名" 的形式指定带命名空间的属性。

type ttmlDoc struct {
	XMLName xml.Name           `xml:"tt"`
	Agents  []ttmlAgent        `xml:"head>metadata>agent"`
	Meta    []ttmlMeta         `xml:"head>metadata>meta"`
	ITunes  ttmlITunesMetadata `xml:"head>metadata>iTunesMetadata"`
	Divs    []ttmlDiv          `xml:"body>div"`
}

// ttmlMeta:AMLL 写在 head 里的 <amll:meta key="…" value="…"/>。
type ttmlMeta struct {
	Key   string `xml:"key,attr"`
	Value string `xml:"value,attr"`
}

// amllHeadNames:head 登记的歌名、专辑,去掉首尾空白与空值,保留文档顺序。
func amllHeadNames(meta []ttmlMeta) (titles, albums []string) {
	for _, m := range meta {
		v := strings.TrimSpace(m.Value)
		if v == "" {
			continue
		}
		switch m.Key {
		case "musicName":
			titles = append(titles, v)
		case "album":
			albums = append(albums, v)
		}
	}
	return titles, albums
}

// amllHeadIDs:head 登记的网易云 ID、QQ ID、ISRC,去掉首尾空白与空值(ISRC 按归一之后判空),保留文档顺序。
func amllHeadIDs(meta []ttmlMeta) (ncm, qq, isrc []string) {
	for _, m := range meta {
		v := strings.TrimSpace(m.Value)
		if m.Key == "isrc" {
			v = normalizeAMLLISRC(v)
		}
		if v == "" {
			continue
		}
		switch m.Key {
		case "ncmMusicId":
			ncm = append(ncm, v)
		case "qqMusicId":
			qq = append(qq, v)
		case "isrc":
			isrc = append(isrc, v)
		}
	}
	return ncm, qq, isrc
}

// ttmlITunesMetadata:head 里 Apple 写法的译文与音译,每行一个 <text for="L1">,按 key 指回正文 <p itunes:key="L1">;
// 以及词曲作者名单(作词作曲不分开,文档顺序)。
type ttmlITunesMetadata struct {
	Translations     []ttmlKeyedBlock `xml:"translations>translation"`
	Transliterations []ttmlKeyedBlock `xml:"transliterations>transliteration"`
	Songwriters      []string         `xml:"songwriters>songwriter"`
}

// ttmlSongwriters:名单去掉首尾空白、空项与重复,保留文档顺序。一个都不剩时为 nil。
func ttmlSongwriters(names []string) []string {
	var out []string
	seen := map[string]bool{}
	for _, n := range names {
		n = strings.TrimSpace(n)
		if n == "" || seen[n] {
			continue
		}
		seen[n] = true
		out = append(out, n)
	}
	return out
}

type ttmlKeyedBlock struct {
	Type  string          `xml:"type,attr"`
	Lang  string          `xml:"http://www.w3.org/XML/1998/namespace lang,attr"`
	Texts []ttmlKeyedText `xml:"text"`
}

// ttmlKeyedText:孩子按文档顺序读,理由同 ttmlLine。
type ttmlKeyedText struct {
	For  string
	Kids []ttmlNode
}

func (t *ttmlKeyedText) UnmarshalXML(d *xml.Decoder, start xml.StartElement) error {
	for _, a := range start.Attr {
		if a.Name.Space == "" && a.Name.Local == "for" {
			t.For = a.Value
		}
	}
	kids, err := decodeTTMLKids(d)
	t.Kids = kids
	return err
}

type ttmlAgent struct {
	Type string `xml:"type,attr"`
	ID   string `xml:"http://www.w3.org/XML/1998/namespace id,attr"`
}

type ttmlDiv struct {
	Lines []ttmlLine `xml:"p"`
}

// 一行/一个 span 的孩子必须按**文档顺序**读,不能用声明式 tag。对拍
// 报「这些歌词没有翻译」,根因就在这里:原来 ttmlLine/ttmlSpan 写的是一个 Spans []ttmlSpan
// 加一个 xml:",chardata" 字段,而 Go 的 encoding/xml 会把一个元素的**全部**直接文本合并成
// 一个字符串 —— 位置信息全丢。而位置就是全部要点,因为
// amll-ttml-db 里两种写法并存:
//
//	<span>What</span> <span>a</span> <span>ride</span>   —— 空格在 span **之间**(父节点 chardata)
//	<span>How </span><span>it </span><span>goes</span>   —— 空格在 span **内部**
//
// 前者的空白收不到,拼出来就是 "Whataride"。往下的连锁反应:粘住的假词翻译器原样返回,
// translate.go 那道「没翻动的行不写进译文」(t == l.text)把整行丢掉 → 用户看到的
// 「没有翻译」。实测用户库 4 首 amll 来源的歌全中,每首 26~42 行粘连。
// 中文那种逐字写法(<span>没</span><span>有</span>)span 之间本来就没有空白,不受影响。
const (
	ttmMetadataNS = "http://www.w3.org/ns/ttml#metadata"
	ttmStylingNS  = "http://www.w3.org/ns/ttml#styling"
	xmlNS         = "http://www.w3.org/XML/1998/namespace"
	itunesTTMLNS  = "http://music.apple.com/lyric-ttml-internal"
)

// TTML 的注音(tts:ruby):container 里一个 base(正文的字)配一个 textContainer / text(注音,带逐字时间)。
const (
	ttmlRubyContainer = "container"
	ttmlRubyBase      = "base"
	ttmlRubyText      = "text"
)

// ttmlNode 是一个元素的一个孩子:Span == nil 表示这是一段字面文本(词之间的空白就在
// 这儿),否则是一个子 span。
type ttmlNode struct {
	Text string
	Span *ttmlSpan
}

type ttmlLine struct {
	Begin string
	End   string
	Agent string
	// Key:itunes:key,head 里的译文 / 音译靠它对回这一行。
	Key  string
	Kids []ttmlNode
}

type ttmlSpan struct {
	Begin string
	End   string
	Role  string
	// Lang:xml:lang,译文 span 用它标语言。
	Lang string
	// Ruby:tts:ruby,注音结构里的位置(ttmlRubyContainer 等)。
	Ruby string
	Kids []ttmlNode
}

// decodeTTMLKids 按文档顺序读完当前元素的孩子(读到它的 EndElement 为止)。
// 只认 span 子元素,其余整枝跳过 —— TTML 里 <p> 下面出现别的元素属于我们不处理的形态,
// 跳过比猜着解析安全。
func decodeTTMLKids(d *xml.Decoder) ([]ttmlNode, error) {
	var kids []ttmlNode
	for {
		tok, err := d.Token()
		if err != nil {
			// 元素没闭合就到头了 = 这份 TTML 坏了。往上冒,让 parseAMLLTTML 整份判废、
			// 退回其它源,别把半份歌词当成功。
			return kids, err
		}
		switch t := tok.(type) {
		case xml.CharData:
			// 立刻转成 string:Token 返回的字节只在下次 Token 之前有效。
			if s := string(t); s != "" {
				kids = append(kids, ttmlNode{Text: s})
			}
		case xml.StartElement:
			if t.Name.Local != "span" {
				if err := d.Skip(); err != nil {
					return kids, err
				}
				continue
			}
			var sp ttmlSpan
			if err := d.DecodeElement(&sp, &t); err != nil {
				return kids, err
			}
			kids = append(kids, ttmlNode{Span: &sp})
		case xml.EndElement:
			return kids, nil
		}
	}
}

func (l *ttmlLine) UnmarshalXML(d *xml.Decoder, start xml.StartElement) error {
	for _, a := range start.Attr {
		switch {
		case a.Name.Space == "" && a.Name.Local == "begin":
			l.Begin = a.Value
		case a.Name.Space == "" && a.Name.Local == "end":
			l.End = a.Value
		case a.Name.Space == ttmMetadataNS && a.Name.Local == "agent":
			l.Agent = a.Value
		case a.Name.Space == itunesTTMLNS && a.Name.Local == "key":
			l.Key = a.Value
		}
	}
	kids, err := decodeTTMLKids(d)
	l.Kids = kids
	return err
}

func (s *ttmlSpan) UnmarshalXML(d *xml.Decoder, start xml.StartElement) error {
	for _, a := range start.Attr {
		switch {
		case a.Name.Space == "" && a.Name.Local == "begin":
			s.Begin = a.Value
		case a.Name.Space == "" && a.Name.Local == "end":
			s.End = a.Value
		case a.Name.Space == ttmMetadataNS && a.Name.Local == "role":
			s.Role = a.Value
		case a.Name.Space == xmlNS && a.Name.Local == "lang":
			s.Lang = a.Value
		case a.Name.Space == ttmStylingNS && a.Name.Local == "ruby":
			s.Ruby = a.Value
		}
	}
	kids, err := decodeTTMLKids(d)
	s.Kids = kids
	return err
}

// text 是这个 span 里的全部字面文本(含子 span,按文档顺序)。
func (s *ttmlSpan) text() string {
	var b strings.Builder
	for _, k := range s.Kids {
		if k.Span == nil {
			b.WriteString(k.Text)
		} else {
			b.WriteString(k.Span.text())
		}
	}
	return b.String()
}

// hasSpanKid:这个 span 里还套着 span —— 它自己不是一个词,要往下拆。
func (s *ttmlSpan) hasSpanKid() bool {
	for _, k := range s.Kids {
		if k.Span != nil {
			return true
		}
	}
	return false
}

// ttmlWord 是一个逐字词。text 里**含**它后面那段分隔空白(原文有的话)——
// 这样 words 拼起来恒等于整行文本,Swift 侧 `plainText = words.joined()` 才对得上
// (对不上会让逐字填色整行不生效,见 MenuBarStatusItem.karaokeFillPath 那道守卫),
// 而且填色边界落在空格之后,跟 amll 里那些本来就把空格写在 span 内部的行完全一致。
type ttmlWord struct {
	begin, end, text string
}

// parseTTMLTime 解析 TTML 的时间戳。见过两种写法:`mm:ss.mmm` 和 `hh:mm:ss.mmm`。
// 返回毫秒;解析不了返回 -1(调用方据此丢弃这一行/这个词)。
func parseTTMLTime(s string) int {
	s = strings.TrimSpace(s)
	if s == "" {
		return -1
	}
	// TTML 的时间有两种写法,两种都要认:
	//   clock-time  "1:01.240" / "0:00:07.439"  —— amll-ttml-db 一律用这种
	//   offset-time "7.439" / "7.439s"          —— Apple 官方歌词用这种
	//
	// 漏掉 offset-time 这一支的后果不是"解析失败"这么显眼,而是**静默丢行**:
	// parseAMLLTTML 对 start<0 的行直接 continue,于是一首歌只剩时间戳恰好跨过 1 分钟
	// (那才会被写成 "1:01.240")的那部分,前一分钟凭空消失、还一声不吭。接 Apple Music
	// 源时实测复现过:ALOISIO《BESO DE ESOS》47 行的歌只解析出 1026 字节,第一行直接是
	// [01:01.24] —— 开头一整段没了。
	//
	// 按 TTML 规范 offset-time 的默认单位就是秒,所以剥掉可选的 s 后缀按秒读。这一支
	// 对 amll 是纯增量:带冒号的串走的还是原来那条路,行为一个字节都没变。
	s = strings.TrimSuffix(s, "s")
	parts := strings.Split(s, ":")
	if len(parts) == 1 {
		v, err := strconv.ParseFloat(parts[0], 64)
		if err != nil || v < 0 {
			return -1
		}
		return int(v*1000 + 0.5)
	}
	if len(parts) < 2 || len(parts) > 3 {
		return -1
	}
	var total float64
	for _, p := range parts {
		v, err := strconv.ParseFloat(p, 64)
		if err != nil || v < 0 {
			return -1
		}
		total = total*60 + v
	}
	return int(total*1000 + 0.5)
}

func formatLRCTime(ms int) string {
	if ms < 0 {
		ms = 0
	}
	return fmt.Sprintf("[%02d:%02d.%02d]", ms/60000, (ms/1000)%60, (ms%1000)/10)
}

// amllSpeakerPrefixes 把 TTML 的 agent 映射成我们的行首前缀。
//
// 为什么要绕这一道:歌词落盘/传给 App 的格式是 .lrc/.yrc 文本,装不下 agent 属性,
// 所以把归属编码成行首前缀,复用 Swift 侧 LyricDuet 那条现成的管线(它认得 v1/v2 这类
// 匿名声部,见 LyricDuet.anonymousMarkers)。
//
// 两个刻意的处理:
//   - group 类型统一写成「合」(已知声部词,直通判据、UI 上居中)。
//   - person/other 按**出现顺序**重新编号成 v1/v2/…,不用原始 xml:id —— 规范惯例是
//     group 用 v1000,直接透传会落到 anonymousMarkers 范围之外。
//   - **只有一位非 group 演唱者时不写前缀**:TTML 规范要求单人歌也标 ttm:agent="v1",
//     照写就是给每一首单人歌的每一行都加个没用的「v1：」,徒增噪音。
func amllSpeakerPrefixes(agents []ttmlAgent) map[string]string {
	var persons []string
	groups := map[string]bool{}
	for _, a := range agents {
		if a.ID == "" {
			continue
		}
		if strings.EqualFold(a.Type, "group") {
			groups[a.ID] = true
		} else {
			persons = append(persons, a.ID)
		}
	}
	out := map[string]string{}
	for id := range groups {
		out[id] = "合"
	}
	if len(persons) < 2 {
		return out
	}
	slices.SortFunc(persons, compareTTMLAgentIDs) // v1 < v2 < … < v10,与 TTML 里的声明顺序一致
	for i, id := range persons {
		if i >= 8 { // anonymousMarkers 只到 v8,超出的不标(极罕见)
			break
		}
		out[id] = fmt.Sprintf("v%d", i+1)
	}
	return out
}

// compareTTMLAgentIDs:演唱者 xml:id 的先后。末尾的数字按大小比(v2 在 v10 前面,按字面比 v10 会排到 v2 前面,超过 9 位
// 演唱者时编号整体错位),前面那段按字面比;都一样时按整串字面比。见 09 章决策 302。
func compareTTMLAgentIDs(a, b string) int {
	ap, an := splitTrailingDigits(a)
	bp, bn := splitTrailingDigits(b)
	if c := strings.Compare(ap, bp); c != 0 {
		return c
	}
	an, bn = strings.TrimLeft(an, "0"), strings.TrimLeft(bn, "0")
	if c := len(an) - len(bn); c != 0 {
		return c
	}
	if c := strings.Compare(an, bn); c != 0 {
		return c
	}
	return strings.Compare(a, b)
}

// splitTrailingDigits 把 s 拆成前段和末尾那串 ASCII 数字(没有就是空串)。
func splitTrailingDigits(s string) (prefix, digits string) {
	i := len(s)
	for i > 0 && s[i-1] >= '0' && s[i-1] <= '9' {
		i--
	}
	return s[:i], s[i:]
}

// ttmlLineAux:一行的附属内容。translations 按文档顺序一段一条,一行可能有几种语言。
type ttmlLineAux struct {
	translations []ttmlLangText
	roman        string
}

type ttmlLangText struct {
	lang, text string
}

// first:这一行的第一段译文。
func (a *ttmlLineAux) first() string {
	if len(a.translations) == 0 {
		return ""
	}
	return a.translations[0].text
}

// in:这一行 lang 那种语言的译文(标签不分大小写);这一行没有那种语言时取没标语言的那段,也没有就为空。
func (a *ttmlLineAux) in(lang string) string {
	untagged := ""
	for _, t := range a.translations {
		switch {
		case t.lang == "":
			if untagged == "" {
				untagged = t.text
			}
		case strings.EqualFold(t.lang, lang):
			return t.text
		}
	}
	return untagged
}

// flattenTTMLLine 把一行的有序孩子拆成「逐字词」「附属内容(译文 / 罗马音)」「背景人声词」三摊。
// span 之间的字面文本(词间空白)挂到**前一个词**的尾巴上,见 ttmlWord 的注释。带角色的 span
// 一律不进逐字词:没认出的角色落进 default 会被当成一个词拼进正文。注音整组收成一个词(ttmlRubyWord)。
// aux 为 nil 时译文、罗马音丢掉,bg 为 nil 时背景人声整枝丢掉(背景人声内部再套的这三样就是这样处理的)。
func flattenTTMLLine(kids []ttmlNode, words *[]ttmlWord, aux *ttmlLineAux, bg *[]ttmlWord) {
	for _, k := range kids {
		if k.Span == nil {
			appendTTMLGap(words, k.Text)
			continue
		}
		sp := k.Span
		switch {
		case sp.Role == amllRoleBackground:
			if bg != nil {
				appendTTMLBackground(bg, sp)
			}
		case sp.Role == amllRoleTranslation:
			if t := strings.TrimSpace(sp.text()); aux != nil && t != "" {
				aux.translations = append(aux.translations, ttmlLangText{lang: strings.TrimSpace(sp.Lang), text: t})
			}
		case sp.Role == amllRoleRoman:
			if aux != nil && aux.roman == "" {
				aux.roman = strings.TrimSpace(sp.text())
			}
		case sp.Role != "":
			continue
		case sp.Ruby == ttmlRubyContainer:
			if w, ok := ttmlRubyWord(sp); ok {
				*words = append(*words, w)
			}
		case sp.hasSpanKid():
			flattenTTMLLine(sp.Kids, words, aux, bg)
		default:
			*words = append(*words, ttmlWord{begin: sp.Begin, end: sp.End, text: sp.text()})
		}
	}
}

// ttmlRubyWord 把一组注音收成一个词:字取 base 里的正文,注音不进正文;时间用 container 自己的,没有时取注音
// 那几段的头尾(AMLL 把逐字时间写在注音上)。base 里没有字时不成词。
func ttmlRubyWord(sp *ttmlSpan) (ttmlWord, bool) {
	var base strings.Builder
	var marks []*ttmlSpan
	collectTTMLRuby(sp.Kids, &base, &marks)
	w := ttmlWord{begin: sp.Begin, end: sp.End, text: base.String()}
	if strings.TrimSpace(w.text) == "" {
		return ttmlWord{}, false
	}
	if w.begin == "" && len(marks) > 0 {
		w.begin, w.end = marks[0].Begin, marks[len(marks)-1].End
	}
	return w, true
}

// collectTTMLRuby:base 的字拼进 base,注音里带时间的 span 按文档顺序收进 marks。
func collectTTMLRuby(kids []ttmlNode, base *strings.Builder, marks *[]*ttmlSpan) {
	for _, k := range kids {
		if k.Span == nil {
			continue
		}
		switch k.Span.Ruby {
		case ttmlRubyBase:
			base.WriteString(k.Span.text())
		case ttmlRubyText:
			appendTimedTTMLSpans(k.Span, marks)
		default:
			collectTTMLRuby(k.Span.Kids, base, marks)
		}
	}
}

// appendTimedTTMLSpans:sp 自己带时间就收它,否则往下收带时间的子 span。
func appendTimedTTMLSpans(sp *ttmlSpan, out *[]*ttmlSpan) {
	if sp.Begin != "" {
		*out = append(*out, sp)
		return
	}
	for _, k := range sp.Kids {
		if k.Span != nil {
			appendTimedTTMLSpans(k.Span, out)
		}
	}
}

// appendTTMLBackground 把一段背景人声的词接到 bg 后面。同一行的第二段起先补一个空格隔开;没有逐字
// 子 span 的整段按一个词收,用这段自己的起止。
func appendTTMLBackground(bg *[]ttmlWord, sp *ttmlSpan) {
	var ws []ttmlWord
	if sp.hasSpanKid() {
		flattenTTMLLine(sp.Kids, &ws, nil, nil)
	} else if t := strings.TrimSpace(sp.text()); t != "" {
		ws = []ttmlWord{{begin: sp.Begin, end: sp.End, text: t}}
	}
	ws = trimTTMLWordEdges(ws)
	if len(ws) == 0 {
		return
	}
	if n := len(*bg); n > 0 && !strings.HasSuffix((*bg)[n-1].text, " ") {
		(*bg)[n-1].text += " "
	}
	*bg = append(*bg, ws...)
}

// appendTTMLGap 把 span 之间那段字面文本并进前一个词。
//
// 空白折成**一个**空格:实测同一份文件里 span 之间有 1 个空格的、也有 4 个的(行尾那种),
// 原样保留会在歌词里留一串洞。非空白内容(极罕见的裸文本)按 trim 后原样留下 —— 丢掉
// 才是真的改歌词。行首那段空白没有可挂的词,直接丢。
func appendTTMLGap(words *[]ttmlWord, raw string) {
	if raw == "" || len(*words) == 0 {
		return
	}
	body := strings.TrimSpace(raw)
	last := &(*words)[len(*words)-1]
	if body == "" {
		if !strings.HasSuffix(last.text, " ") {
			last.text += " "
		}
		return
	}
	if strings.HasPrefix(raw, " ") || strings.HasPrefix(raw, "\t") ||
		strings.HasPrefix(raw, "\n") || strings.HasPrefix(raw, "\r") {
		body = " " + body
	}
	if strings.HasSuffix(raw, " ") || strings.HasSuffix(raw, "\t") ||
		strings.HasSuffix(raw, "\n") || strings.HasSuffix(raw, "\r") {
		body += " "
	}
	last.text += body
}

// trimTTMLWordEdges 去掉整行首尾的空白:整行文本是 words **原样**拼出来的,首尾留着空白
// 会让逐字填色多出一段永远填不满的宽度。变空的词直接剔掉(它本来也进不了 YRC)。
func trimTTMLWordEdges(words []ttmlWord) []ttmlWord {
	const cut = " \t\r\n"
	for len(words) > 0 {
		t := strings.TrimLeft(words[0].text, cut)
		if t == "" {
			words = words[1:]
			continue
		}
		words[0].text = t
		break
	}
	for len(words) > 0 {
		t := strings.TrimRight(words[len(words)-1].text, cut)
		if t == "" {
			words = words[:len(words)-1]
			continue
		}
		words[len(words)-1].text = t
		break
	}
	return words
}

// ttmlParsedLine:一行正文解析完的样子。
type ttmlParsedLine struct {
	start, end int
	key        string
	prefix     string
	body       string
	words, bg  []ttmlWord
	aux        ttmlLineAux
}

// parseAMLLTTML 把一份 TTML 转成整行 LRC / 逐字 YRC / 译文 LRC / 罗马音 LRC。每行的译文取这一行的第一段。
func parseAMLLTTML(raw string) (amllResult, bool) {
	return parseTTMLLyrics(raw, "", false)
}

// parseAMLLTTMLFor 是 amll 取回的 TTML 用的版本,跟 parseAMLLTTML 有两处不同:行内译文整首挑一种语言
// (amllPickTranslationLang,按 target),挑中的语言记进 trLang;行内一段译文 / 罗马音都没有时,用 head 里
// <iTunesMetadata> 的译文 / 音译(amllHeadTranslation / amllHeadTransliteration)。
func parseAMLLTTMLFor(raw, target string) (amllResult, bool) {
	return parseTTMLLyrics(raw, target, true)
}

func parseTTMLLyrics(raw, target string, amll bool) (amllResult, bool) {
	var doc ttmlDoc
	if err := xml.Unmarshal([]byte(raw), &doc); err != nil {
		return amllResult{}, false
	}
	prefixes := amllSpeakerPrefixes(doc.Agents)
	var lines []ttmlParsedLine
	distinctPersons := map[string]bool{}
	for _, div := range doc.Divs {
		for _, ln := range div.Lines {
			start := parseTTMLTime(ln.Begin)
			if start < 0 {
				continue
			}
			l := ttmlParsedLine{start: start, end: parseTTMLTime(ln.End), key: ln.Key}
			flattenTTMLLine(ln.Kids, &l.words, &l.aux, &l.bg)
			l.words = trimTTMLWordEdges(l.words)

			if p, ok := prefixes[ln.Agent]; ok {
				l.prefix = p + "："
				if p != "合" {
					distinctPersons[p] = true
				}
			}

			// 整行文本:优先拼逐字词(**原样**拼接,分隔空白已经在词里了 —— 见 ttmlWord),
			// 没有逐字数据时退回 <p> 自己的字面文本。
			l.body = ttmlWordsText(l.words)
			if l.body == "" {
				l.body = strings.TrimSpace(ttmlLiteralText(ln.Kids))
			}
			if l.body == "" {
				continue
			}
			lines = append(lines, l)
		}
	}
	if len(lines) == 0 {
		return amllResult{}, false
	}
	trLang := ""
	pick := (*ttmlLineAux).first
	if amll {
		trLang = amllPickTranslationLang(lines, target)
		pick = func(a *ttmlLineAux) string { return a.in(trLang) }
	}
	var lrc, yrc, tr, roma, bg strings.Builder
	for i := range lines {
		l := &lines[i]
		lrc.WriteString(formatLRCTime(l.start) + l.prefix + l.body + "\n")
		if t := pick(&l.aux); t != "" {
			tr.WriteString(formatLRCTime(l.start) + t + "\n")
		}
		if l.aux.roman != "" {
			roma.WriteString(formatLRCTime(l.start) + l.aux.roman + "\n")
		}
		if w := buildYRCLine(l.start, l.end, l.prefix, l.words); w != "" {
			yrc.WriteString(w + "\n")
		}
		if w := buildYRCLine(l.start, l.end, "", trimTTMLWordEdges(l.bg)); w != "" {
			bg.WriteString(w + "\n")
		}
	}
	r := amllResult{
		lrc:     lrc.String(),
		yrc:     yrc.String(),
		tr:      tr.String(),
		roma:    roma.String(),
		bg:      bg.String(),
		hasDuet: len(distinctPersons) >= 2,
	}
	r.songwriters = ttmlSongwriters(doc.ITunes.Songwriters)
	if !amll {
		return r, true
	}
	r.ncmIDs, r.qqIDs, r.isrcs = amllHeadIDs(doc.Meta)
	r.headTitles, r.headAlbums = amllHeadNames(doc.Meta)
	if r.tr != "" {
		r.trLang = amllTrLangTag(trLang)
	} else if t, lang := amllHeadTranslation(doc.ITunes, lines, target); t != "" {
		r.tr, r.trLang = t, amllTrLangTag(lang)
	}
	if r.roma == "" {
		r.roma = amllHeadTransliteration(doc.ITunes, lines, romaScriptOf(r.lrc) == scriptHan)
	}
	return r, true
}

// amllPickTranslationLang:这份 TTML 的行内译文用哪种语言。各行出现过的语言标签里跟 target 最贴的那个
// (amllTranslationLangRank),一样贴时取先出现的;一个标签都没有时为空。
func amllPickTranslationLang(lines []ttmlParsedLine, target string) string {
	best, bestRank := "", -1
	for i := range lines {
		for _, t := range lines[i].aux.translations {
			if t.lang == "" {
				continue
			}
			if r := amllTranslationLangRank(t.lang, target); r > bestRank {
				best, bestRank = t.lang, r
			}
		}
	}
	return best
}

// amllTranslationLangRank:译文的语言标签跟目标语言有多贴。2 = 同一种语言(中文还要简繁一致),1 = 中文但简繁不同,
// 0 = 别的语言。设置里的中文只有一个 zh,按简体算。
func amllTranslationLangRank(tag, target string) int {
	tb, gb := ttmlLangBase(tag), ttmlLangBase(target)
	if tb == "" || tb != gb {
		return 0
	}
	if tb == "zh" && ttmlLangTraditionalChinese(tag) != ttmlLangTraditionalChinese(target) {
		return 1
	}
	return 2
}

// amllTrLangTag:记进 LyricsTrLang 的写法。中文简体记 zh、繁体记 zh-Hant,别的语言记主语言子标签;空标签为空。
func amllTrLangTag(tag string) string {
	base := ttmlLangBase(tag)
	if base == "zh" && ttmlLangTraditionalChinese(tag) {
		return "zh-Hant"
	}
	return base
}

// ttmlLangBase:语言标签的主语言子标签,小写。
func ttmlLangBase(tag string) string {
	tag = strings.ToLower(strings.TrimSpace(tag))
	if i := strings.IndexAny(tag, "-_"); i >= 0 {
		tag = tag[:i]
	}
	return tag
}

// ttmlLangTraditionalChinese:标签写的是繁体中文(Hant 文字,或台湾、香港、澳门地区)。
func ttmlLangTraditionalChinese(tag string) bool {
	for _, part := range strings.FieldsFunc(strings.ToLower(tag), func(r rune) bool { return r == '-' || r == '_' }) {
		switch part {
		case "hant", "tw", "hk", "mo":
			return true
		}
	}
	return false
}

// amllHeadTranslation:head 里 <translations> 的译文。只认 type 是 subtitle 或者没写 type 的(replacement 是同一种语言
// 换字形,不是译文);有几份时按 amllTranslationLangRank 挑,一样贴时取先出现的。返回译文 LRC 和它的语言标签。
func amllHeadTranslation(meta ttmlITunesMetadata, lines []ttmlParsedLine, target string) (string, string) {
	var picked *ttmlKeyedBlock
	bestRank := -1
	for i := range meta.Translations {
		b := &meta.Translations[i]
		if b.Type != "" && b.Type != "subtitle" {
			continue
		}
		if r := amllTranslationLangRank(b.Lang, target); r > bestRank {
			picked, bestRank = b, r
		}
	}
	if picked == nil {
		return "", ""
	}
	tr := ttmlKeyedLRC(picked.Texts, lines, func(t *ttmlKeyedText, _ *ttmlParsedLine) string {
		return strings.Join(strings.Fields(ttmlLiteralText(t.Kids)), " ")
	})
	if tr == "" {
		return "", ""
	}
	return tr, strings.TrimSpace(picked.Lang)
}

// amllHeadTransliteration:head 里 <transliterations> 的第一份音译,每行怎么拼见 amllRomanLine。perSyllable:正文是中文
// (一个字一个音节)。
func amllHeadTransliteration(meta ttmlITunesMetadata, lines []ttmlParsedLine, perSyllable bool) string {
	if len(meta.Transliterations) == 0 {
		return ""
	}
	return ttmlKeyedLRC(meta.Transliterations[0].Texts, lines, func(t *ttmlKeyedText, l *ttmlParsedLine) string {
		return amllRomanLine(t.Kids, l.words, perSyllable)
	})
}

// ttmlKeyedLRC 把 <text for="Lxxx"> 按 key 挂回正文那一行的行首时间,拼成 LRC;对不上正文的、拼出来是空的行丢掉。
func ttmlKeyedLRC(texts []ttmlKeyedText, lines []ttmlParsedLine, line func(t *ttmlKeyedText, l *ttmlParsedLine) string) string {
	byKey := map[string]*ttmlParsedLine{}
	for i := range lines {
		if k := lines[i].key; k != "" {
			if _, dup := byKey[k]; !dup {
				byKey[k] = &lines[i]
			}
		}
	}
	type out struct {
		ms   int
		text string
	}
	var got []out
	for i := range texts {
		l, ok := byKey[texts[i].For]
		if !ok {
			continue
		}
		if s := line(&texts[i], l); s != "" {
			got = append(got, out{l.start, s})
		}
	}
	sort.SliceStable(got, func(i, j int) bool { return got[i].ms < got[j].ms })
	var b strings.Builder
	for _, o := range got {
		b.WriteString(formatLRCTime(o.ms) + o.text + "\n")
	}
	return b.String()
}

// amllRomanLine 把一行音译(一串 span)拼成整行。AMLL 的音译 span 跟正文的逐字 span 一一对应(起点相同),多数不写词间
// 空白,词的分界要从正文里看:span 之间(或 span 首尾)原文有空白就留一个空格;没有空白时,正文里同一起点的那个词后面
// 带空白(词的分界),或者正文是中文(perSyllable,一个字一个音节),也补一个空格。span 中间的空白隔开的是同一个字的
// 几个音节,去掉。带角色的 span(背景人声那段的音译)不是这一行的,跳过,见 09 章决策 334。
func amllRomanLine(kids []ttmlNode, words []ttmlWord, perSyllable bool) string {
	gapAfter := map[int]bool{}
	for _, w := range words {
		if strings.HasSuffix(w.text, " ") {
			gapAfter[parseTTMLTime(w.begin)] = true
		}
	}
	const blank = " \t\r\n"
	var b strings.Builder
	space, prev := false, -1
	for _, k := range kids {
		if k.Span != nil && k.Span.Role != "" {
			continue
		}
		raw := k.Text
		if k.Span != nil {
			raw = ttmlLiteralText(k.Span.Kids)
		}
		t := strings.Join(strings.Fields(raw), "")
		if t == "" {
			space = space || raw != ""
			continue
		}
		lead := raw != strings.TrimLeft(raw, blank)
		if b.Len() > 0 && (space || lead || perSyllable || (prev >= 0 && gapAfter[prev])) {
			b.WriteByte(' ')
		}
		b.WriteString(t)
		space = raw != strings.TrimRight(raw, blank)
		prev = -1
		if k.Span != nil {
			prev = parseTTMLTime(k.Span.Begin)
		}
	}
	return b.String()
}

// ttmlWordsText 把逐字词原样拼成整行文本。**必须**跟 buildYRCLine 写进 YRC 的那串词
// 逐字节一致 —— Swift 侧靠 `plainText == words.joined()` 判断这一行的逐字数据可不可信。
func ttmlWordsText(words []ttmlWord) string {
	var b strings.Builder
	for _, w := range words {
		b.WriteString(w.text)
	}
	return b.String()
}

// ttmlLiteralText 是一个元素里的正文字面文本(含子 span),给「这一行没有逐字数据」兜底。
// 带角色的 span(背景人声 / 译文 / 罗马音)不算正文,跳过;注音只取 base 里的字。
func ttmlLiteralText(kids []ttmlNode) string {
	var b strings.Builder
	for _, k := range kids {
		switch {
		case k.Span == nil:
			b.WriteString(k.Text)
		case k.Span.Role != "":
			continue
		case k.Span.Ruby == ttmlRubyContainer:
			var marks []*ttmlSpan
			collectTTMLRuby(k.Span.Kids, &b, &marks)
		default:
			b.WriteString(ttmlLiteralText(k.Span.Kids))
		}
	}
	return b.String()
}

// buildYRCLine 拼一行 YRC:`[行始,行长](词始,词长,0)词…`,与 YRCParser 的语法一致。
//
// 前缀作为**独立的一个词**塞在最前面,时长 0 —— Swift 侧 LyricDuet.planWords 会按字符数
// 把它剥掉,时长 0 保证剥不干净时也不会占用可见的发声时间。
func buildYRCLine(startMs, endMs int, prefix string, words []ttmlWord) string {
	type w struct {
		start, dur int
		text       string
	}
	var ws []w
	for _, sp := range words {
		s, e := parseTTMLTime(sp.begin), parseTTMLTime(sp.end)
		if s < 0 || e < s || sp.text == "" {
			continue
		}
		ws = append(ws, w{s, e - s, sp.text})
	}
	if len(ws) == 0 {
		return ""
	}
	if endMs < startMs {
		endMs = ws[len(ws)-1].start + ws[len(ws)-1].dur
	}
	var b strings.Builder
	fmt.Fprintf(&b, "[%d,%d]", startMs, endMs-startMs)
	if prefix != "" {
		fmt.Fprintf(&b, "(%d,0,0)%s", startMs, prefix)
	}
	for _, x := range ws {
		fmt.Fprintf(&b, "(%d,%d,0)%s", x.start, x.dur, x.text)
	}
	return b.String()
}

// amllFetchResult:一次按平台目录 + 音乐 ID 取词的结果。answered:有一处答了(找到或 404),全都没问成时为 false;
// offline:三个镜像加官方接口全是传输层失败(amllTransportFailure),多半是断网了。
type amllFetchResult struct {
	ttml                     string
	found, answered, offline bool
}

// amllFetch 按平台目录 + 音乐 ID 直取 TTML。404 = 这首歌不在库里,不是错误。按 amllBases 的顺序试,
// 只有没问成(传输失败、拒绝码、5xx 等非 200、非 404)才换镜像;404 是答了,不换。三个都没问成时再问官方接口
// (amllFetchAPI)。
func amllFetch(ctx context.Context, platformDir, musicID string) amllFetchResult {
	var out amllFetchResult
	if platformDir == "" || musicID == "" {
		return out
	}
	transport := 0
	err := tryEach(ctx, amllBases, func(base string) error {
		body, ok, err := amllFetchAt(ctx, base, platformDir, musicID)
		if err == nil {
			out.ttml, out.found, out.answered = body, ok, true
		} else if amllTransportFailure(err) {
			transport++
		}
		return err
	})
	if err != nil && ctx.Err() == nil {
		body, ok, err := amllFetchAPI(ctx, platformDir, musicID)
		switch {
		case err == nil:
			out.ttml, out.found, out.answered = body, ok, true
		case amllTransportFailure(err) && transport == len(amllBases) && ctx.Err() == nil:
			out.offline = true
		}
	}
	return out
}

// amllLayoutParserName:parserdrift.go 里这条路径的名字。索引里登记了的 ID 取回来却是 404,或者取回来的 TTML 解不出来,
// 说明 amll-ttml-db 的目录布局(`{平台}-lyrics/{id}.ttml`)或格式变了;404 一律当「库里没有」的话,整源会静默变空。
const amllLayoutParserName = "amll-ttml-db"

// noteAMLLFetchShape:一次按 ID 取词的结果记进解析漂移计数。listed:这个 ID 在索引里;parsed:取回的 TTML 解得开。
// 没问成、不在索引里的 404 都不算(那不说明上游变了)。
func noteAMLLFetchShape(dir, id string, listed, found, answered, parsed bool) {
	switch {
	case found && parsed:
		noteParserRecognized(amllLayoutParserName)
	case found:
		noteParserUnrecognized(amllLayoutParserName, "ttml not parseable: "+dir+"/"+id)
	case listed && answered:
		noteParserUnrecognized(amllLayoutParserName, "indexed id answered 404: "+dir+"/"+id)
	}
}

// amllAPIBase:AMLL 官方的 HTTP 接口。词库跟 amll-ttml-db 同步,同一首的 TTML 逐字节相同,只是包在 JSON 里
// (`{"data":{"lyrics":"<tt…>"}}`);没有整份索引的下载,所以只当取词的最后一个备用。
const amllAPIBase = "https://api.amll.dev"

// amllAPIIDParams:平台目录对应官方接口 /v1/lyrics/get 的哪个查询参数。几个平台的参数一起传是按交集匹配,所以一次只传一个。
var amllAPIIDParams = map[string]string{
	"am-lyrics":      "appleMusicId",
	"spotify-lyrics": "spotifyId",
	"ncm-lyrics":     "ncmMusicId",
	"qq-lyrics":      "qqMusicId",
}

// amllFetchAPI 按平台 ID 问官方接口。返回约定同 amllFetchAt:err 非 nil 是没问成;ok=false、err=nil 是 404(库里没有)。
func amllFetchAPI(ctx context.Context, platformDir, musicID string) (string, bool, error) {
	param, ok := amllAPIIDParams[platformDir]
	if !ok {
		return "", false, nil
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet,
		amllAPIBase+"/v1/lyrics/get?"+neturl.Values{param: {musicID}}.Encode(), nil)
	if err != nil {
		return "", false, err
	}
	resp, err := doHTTPTracked(lyricHTTPClient(amllHTTPTimeout), req)
	if err != nil {
		return "", false, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		amllReportAccepted(req.URL)
		return "", false, nil
	}
	if resp.StatusCode != http.StatusOK {
		if amllRejectedStatus(resp.StatusCode) {
			amllReportRejected(req.URL)
		}
		return "", false, fmt.Errorf("status %d", resp.StatusCode)
	}
	var out struct {
		Data struct {
			Lyrics string `json:"lyrics"`
		} `json:"data"`
	}
	if err := decodeLyricSourceJSON(req, resp, 8<<20, &out); err != nil {
		return "", false, err
	}
	amllReportAccepted(req.URL)
	if strings.TrimSpace(out.Data.Lyrics) == "" {
		return "", false, nil
	}
	return out.Data.Lyrics, true, nil
}

// amllRepoFileURL:平台目录 + 音乐 ID 那份 TTML 在仓库里的 GitHub 页面(`{仓库}/blob/main/{平台}-lyrics/{id}.ttml`,
// 镜像和官方接口给的是同一份);拼出来的地址过不了 amllPageURL(ID 里有别的字符)时退回仓库主页。
func amllRepoFileURL(dir, id string) string {
	if u := amllPageURL(amllRepoURL + "/blob/main/" + dir + "/" + id + ".ttml"); u != "" {
		return u
	}
	return amllRepoURL
}

// amllPageURL:只收 amll-ttml-db 仓库自己的 GitHub 页面:https、github.com、默认端口,路径是 /amll-dev/amll-ttml-db
// 或在它下面,每段只有字母、数字和「._-」且不是「.」「..」,不带查询串和片段。别的地址(含 github.com 上别的仓库、
// 百分号编码过的路径)一律当没给。App 侧 LyricsSourceLink.url 同一口径,两边一起改。纯函数,便于单测。
func amllPageURL(raw string) string {
	u, err := neturl.Parse(strings.TrimSpace(raw))
	if err != nil || u.Scheme != "https" || u.User != nil || (u.Port() != "" && u.Port() != "443") ||
		strings.ToLower(u.Hostname()) != "github.com" || u.Opaque != "" || u.RawQuery != "" || u.ForceQuery ||
		u.Fragment != "" || strings.ContainsAny(raw, "?#") {
		return ""
	}
	segs := strings.Split(u.EscapedPath(), "/")
	if len(segs) < 3 || segs[0] != "" || segs[1] != "amll-dev" || segs[2] != "amll-ttml-db" {
		return ""
	}
	for _, s := range segs[1:] {
		if !amllPageSegment(s) {
			return ""
		}
	}
	return u.String()
}

// amllPageTarget:来源链接(amllRepoFileURL 拼的那种)指向的平台目录和 ID。不是仓库里某一份 TTML 的页面时 ok 为 false。
func amllPageTarget(pageURL string) (dir, id string, ok bool) {
	u := amllPageURL(pageURL)
	rest, found := strings.CutPrefix(u, amllRepoURL+"/blob/main/")
	if !found {
		return "", "", false
	}
	dir, file, found := strings.Cut(rest, "/")
	id, isTTML := strings.CutSuffix(file, ".ttml")
	if _, known := amllAPIIDParams[dir]; !found || !isTTML || !known || id == "" || strings.Contains(id, "/") {
		return "", "", false
	}
	return dir, id, true
}

// amllLyricAt 按平台目录和 ID 取那一份,不比别的线索(补背景人声按来源链接重取用,bgbackfill.go)。索引在手、够新时,不在
// 索引里的不发请求。
func amllLyricAt(ctx context.Context, dir, id string) amllResult {
	listed := false
	if idx := sharedAMLLIndexStore().current(); idx != nil {
		_, listed = idx.entryFor(dir, id)
		if !listed && idx.gates(time.Now()) {
			return amllResult{}
		}
	}
	res := amllFetch(ctx, dir, id)
	r, parsed := amllResult{}, false
	if res.found {
		r, parsed = parseAMLLTTMLFor(res.ttml, "")
	}
	noteAMLLFetchShape(dir, id, listed, res.found, res.answered, parsed)
	if !parsed {
		return amllResult{}
	}
	return r
}

// amllPageSegment:路径里的一段只有 ASCII 字母、数字和「._-」,而且不是「.」「..」。
func amllPageSegment(s string) bool {
	if s == "" || s == "." || s == ".." {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !('a' <= c && c <= 'z' || 'A' <= c && c <= 'Z' || '0' <= c && c <= '9' || c == '.' || c == '_' || c == '-') {
			return false
		}
	}
	return true
}

// amllFetchAt:err 非 nil 是没问成;ok=false、err=nil 是 404(库里没有)。
func amllFetchAt(ctx context.Context, base, platformDir, musicID string) (string, bool, error) {
	url := fmt.Sprintf("%s/%s/%s.ttml", base, platformDir, musicID)
	client := lyricHTTPClient(amllHTTPTimeout)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return "", false, err
	}
	resp, err := doHTTPTracked(client, req)
	if err != nil {
		return "", false, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		amllReportAccepted(req.URL)
		return "", false, nil
	}
	if resp.StatusCode != http.StatusOK {
		if amllRejectedStatus(resp.StatusCode) {
			amllReportRejected(req.URL)
		}
		return "", false, fmt.Errorf("status %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return "", false, err
	}
	amllReportAccepted(req.URL)
	return string(body), true, nil
}

// amllSkippedForMissingIDs:本进程里 amll 是否有过"索引不在手、四个 ID 也都为空、一个请求都没发"的一轮。
// 给 searchcli.go 的 lyricSourceFailureReasons 派生 upstream_unreachable 用(见
// lyricsourcefailure.go 该常量的注释):没有这个信号,弹窗分不清"amll 查过了没有"和"amll 根本
// 没法查"。索引在手时 ID 都为空也照样按 ISRC / 歌名查过,不算。只置位不复位 —— search-lyrics 是一次性进程,
// 读到的就是这次搜索的事实;常驻引擎里没人读它。
var amllSkippedForMissingIDs atomic.Bool

func amllSkippedForMissingIDsNow() bool { return amllSkippedForMissingIDs.Load() }

// amllQuery:amll 这一轮手上的线索。四个 ID 按 amllLyric 的顺序直取;isrc 与歌名 / 歌手 / 专辑 / 时长只用来在索引里找
// (amllIndex.lookup)。translationLang:行内译文按它挑语言(parseAMLLTTMLFor)。
type amllQuery struct {
	neteaseID, qqID, appleCatalogID, spotifyTrackID string
	isrc                                            string
	artist, title, album                            string
	durationSecs                                    float64
	translationLang                                 string
}

// amllProvider 把 amllLyric 接到 LyricProvider 上。结果整份在 amll 里,源名由调度填(runLyricProvider)。网易云、QQ 这一轮
// 搜到的曲目 ID 经环境拿(env.TrackIDFrom,要 privTrackIDConsume):调度起它之前已经把这两个编号等齐,两个源被跳过或
// 没搜到时是空串。ISRC 按不带编号的歌名取(lyricSourceISRC),在索引里按歌名找用带编号的那份 SourceTitle。
type amllProvider struct{ desc *ProviderDescriptor }

func (p amllProvider) Descriptor() *ProviderDescriptor { return p.desc }

// HasISRC:本地索引里有没有这个 ISRC 的条目。
func (p amllProvider) HasISRC(isrc string) bool {
	return sharedAMLLIndexStore().current().hasISRC(isrc)
}

func (p amllProvider) Resolve(ctx context.Context, q ProviderQuery, env RoundEnv) SourceResult {
	neteaseID, qqID := env.TrackIDFrom(lyricSourceNetease), env.TrackIDFrom(lyricSourceQQ)
	// Apple / Spotify 的曲目 ID 由播放侧顺带记下(见 platformtrackid.go),这里只读。
	// 别名轮 / 拆分身份轮传的是改写过的署名,那时必然落空、退回只用上面两个 ID。
	appleCatalogID, spotifyTrackID := env.PlaybackTrackIDs(ctx)
	return SourceResult{amll: amllLyric(ctx, amllQuery{
		neteaseID: neteaseID, qqID: qqID, appleCatalogID: appleCatalogID, spotifyTrackID: spotifyTrackID,
		isrc: lyricSourceISRC(ctx, q.Artist, q.Title, q.Album), artist: q.Artist, title: q.SourceTitle, album: q.Album,
		durationSecs: q.DurationSecs, translationLang: features().LyricsTranslationLanguage,
	})}
}

// amllLyric 先按各平台的曲目 ID 查 amll-ttml-db,挨个试,第一份解析得出来的就是结果;都没有时按 ISRC、歌名在索引里找
// (amllIndex.lookup),找到的那份还要过 amllLookupFits。索引在手、够新时,不在索引里的 ID 不发请求;没有索引时照旧
// 按 ID 直取,不找。
//
// # 顺序按「这个 ID 有多可信」排,不按「哪份索引最全」排
//
// apple / spotify 两个 ID 是**系统在播放时直接给的**,就是用户耳朵里那一条录音本身
// (来源与校验见 platformtrackid.go);ncm / qq 两个是**搜出来的**,可能搜到同名的
// 另一版录音 —— 本文件头注记过这个坑:Live 版在 amll 里有自己的 songID。
//
// 所以哪怕 ncm 那份索引更全(实测 3,116 / 3,281 条有 ncm ID,am 只有
// 2,108),也要把两个精确 ID 排在前面:先拿到**对的那一份**,比先拿到**某一份**重要。
// 这跟本仓「一个已知错误的证据比没有证据更糟」是同一条立场。
//
// 纯覆盖率上这两条几乎不多拿:实测 3,281 条里「ncm/qq 都没有、只有 apple 或
// spotify」的仅 34 条(1%)。真正的收益是**解开一处耦合** —— 此前 amll 的 ID 全部
// 来自网易云 / QQ 两个源,用户在「歌词来源」里把这两个一关,amll 就静默空手而归,
// 哪怕库里有这首歌。
func amllLyric(ctx context.Context, q amllQuery) amllResult {
	idx := sharedAMLLIndexStore().current()
	if idx == nil && q.neteaseID == "" && q.qqID == "" && q.appleCatalogID == "" && q.spotifyTrackID == "" {
		amllSkippedForMissingIDs.Store(true)
		return amllResult{}
	}
	gate := idx != nil && idx.gates(time.Now())
	round := newAMLLFetchRound()
	// tried:这一轮问过的索引条目。几个 ID 多半登记在同一条上(同一份歌词),问过的不再按别的 ID 问。
	tried := map[int]bool{}
	// searched:网易云 / QQ 搜出来的 ID,可能是同名的另一次录音。重录版跟原版的时长常常差不多,递 ID 那一家的时长闸挡不住
	// (qqAMLLTrackID / neteaseAMLLTrackID),这里按 head 登记的歌名专辑再核一次重录标记。见 09 章决策 466。
	for _, try := range []struct {
		dir, id  string
		searched bool
	}{
		{"am-lyrics", q.appleCatalogID, false},
		{"spotify-lyrics", q.spotifyTrackID, false},
		{"ncm-lyrics", q.neteaseID, true},
		{"qq-lyrics", q.qqID, true},
	} {
		if try.id == "" {
			continue
		}
		listed := false
		if idx != nil {
			i, inIndex := idx.entryFor(try.dir, try.id)
			if (!inIndex && gate) || (inIndex && tried[i]) {
				continue
			}
			if inIndex {
				tried[i] = true
			}
			listed = inIndex
		}
		res := round.fetch(ctx, try.dir, try.id)
		r, parsed := amllResult{}, false
		if res.found {
			r, parsed = parseAMLLTTMLFor(res.ttml, q.translationLang)
		}
		noteAMLLFetchShape(try.dir, try.id, listed, res.found, res.answered, parsed)
		if !parsed {
			continue
		}
		if try.searched && r.rerecordingMismatch(q.title, q.album) {
			log.Printf("amll: %s/%s is another recording of %q (re-recording marker differs), skipped", try.dir, try.id, q.title)
			continue
		}
		r.platform, r.pageURL = try.dir, amllRepoFileURL(try.dir, try.id)
		return r
	}
	if idx == nil {
		return amllResult{}
	}
	for _, m := range idx.lookup(q) {
		if tried[m.entry] {
			continue
		}
		dir, id := idx.fetchTarget(m.entry)
		res := round.fetch(ctx, dir, id)
		r, parsed := amllResult{}, false
		if res.found {
			r, parsed = parseAMLLTTMLFor(res.ttml, q.translationLang)
		}
		noteAMLLFetchShape(dir, id, true, res.found, res.answered, parsed)
		if !parsed || !amllLookupFits(m, r, q.durationSecs) {
			continue
		}
		r.matchTitle, r.matchArtist, r.matchAlbum = m.title, m.artist, m.album
		r.pageURL = amllRepoFileURL(dir, id)
		return r
	}
	return amllResult{}
}
