package main

import (
	"encoding/xml"
	neturl "net/url"
	"regexp"
	"strings"
	"unicode"
)

// lyricsCreditRecord 是一份歌词要跟着显示的出处:出自哪个社区库、它的歌词页、提交者。有它的歌词,App 在每个显示歌词的地方
// 注明「Lyrics from Unison」和提交者(显示处的全表见 14 章决策 366)。取值可比较,跟条目里别的歌词栏一起写、一起清。
//
// 两种来法:Unison 这个来源取回来的(字段齐全,能按 Query 复查);ytm-rs 存在本机的那份出自 Unison(只有 By 和 Page:
// 它没存提交者,也没存能复查的东西)。
type lyricsCreditRecord struct {
	// By:出自哪个社区库,目前只有 lyricsCreditUnison。空 = 没有要注明的出处。
	By string `json:"by,omitempty"`
	// Page:这份歌词在那边的页面。
	Page string `json:"page,omitempty"`
	// Submitter / SubmitterID:提交者的名字和编号。名字缺的不写。
	Submitter   string `json:"submitter,omitempty"`
	SubmitterID string `json:"submitter_id,omitempty"`
	// ID:这份歌词在那边的编号。同一首歌可以有几个人交的几份,认的是这一份。
	ID int64 `json:"id,omitempty"`
	// Query / ETag:取到它的那个查询(查询串原文)和应答的 ETag,复查用同一个查询带 If-None-Match 问。ETag 按查询算,换一个查询对不上。
	Query string `json:"query,omitempty"`
	ETag  string `json:"etag,omitempty"`
	// CheckedAt:上一次跟对方核对过(取到、或答了没变)的时刻,Unix 秒。
	CheckedAt int64 `json:"checked_at,omitempty"`
}

const lyricsCreditUnison = "unison"

// fieldLyricsCreditBy:enrichEntry.fields() 里标着「这份歌词要注明出处」的那一栏,值是 lyricsCreditRecord.By。
const fieldLyricsCreditBy = "lyrics_credit_by"

// publicLyrics:enr 里的歌词能不能随「正在播放」送到 ListenBrainz 和网页中继。要注明出处的不送:那两处不显示出处,歌词又是公开的。
func publicLyrics(enr map[string]string) bool { return enr[fieldLyricsCreditBy] == "" }

func (c lyricsCreditRecord) IsZero() bool { return c == lyricsCreditRecord{} }

// recheckable:记着能去复查的东西。
func (c lyricsCreditRecord) recheckable() bool {
	return c.By == lyricsCreditUnison && c.ID > 0 && c.Query != "" && c.ETag != ""
}

const (
	unisonSiteHost = "unison.betterlyrics.org"
	// lyricsCreditNameMax:提交者名字最多留多少个字。
	lyricsCreditNameMax = 64
)

var (
	unisonVideoIDRe   = regexp.MustCompile(`^[A-Za-z0-9_-]{1,32}$`)
	unisonSubmitterRe = regexp.MustCompile(`^[A-Za-z0-9_-]{1,128}$`)
)

// unisonSongPage:一个视频编号在 Unison 上的歌词页。编号不像编号时为空。
func unisonSongPage(videoID string) string {
	if !unisonVideoIDRe.MatchString(videoID) {
		return ""
	}
	return "https://" + unisonSiteHost + "/song/" + videoID
}

// unisonPageURL:Unison 歌词页地址核过之后的样子。只认 https、本站、`/song/<编号>`,不带查询和片段。App 侧 LyricsSourceLink 同一口径。
func unisonPageURL(raw string) string {
	u, err := neturl.Parse(strings.TrimSpace(raw))
	if err != nil || u.Scheme != "https" || u.User != nil || (u.Port() != "" && u.Port() != "443") ||
		u.RawQuery != "" || u.Fragment != "" || !strings.EqualFold(u.Hostname(), unisonSiteHost) {
		return ""
	}
	id, ok := strings.CutPrefix(u.Path, "/song/")
	if !ok {
		return ""
	}
	return unisonSongPage(id)
}

// lyricsCreditName:提交者名字整理成一行:控制字符、换行、方向控制符去掉,空白并成一个,太长的截断。
func lyricsCreditName(raw string) string {
	clean := strings.Map(func(r rune) rune {
		switch {
		case unicode.IsSpace(r):
			return ' '
		case unicode.IsControl(r), unicode.Is(unicode.Cf, r) && r != '\u200d':
			return -1
		}
		return r
	}, raw)
	clean = strings.Join(strings.Fields(clean), " ")
	if rs := []rune(clean); len(rs) > lyricsCreditNameMax {
		clean = strings.TrimSpace(string(rs[:lyricsCreditNameMax]))
	}
	return clean
}

// verified:从外面读进来的一份(App 传回的候选)核过之后的样子:认不出的库、地址不对的整份不要;提交者编号不像编号的只去掉编号。
func (c lyricsCreditRecord) verified() lyricsCreditRecord {
	page := unisonPageURL(c.Page)
	if c.By != lyricsCreditUnison || page == "" {
		return lyricsCreditRecord{}
	}
	c.Page, c.Submitter = page, lyricsCreditName(c.Submitter)
	if !unisonSubmitterRe.MatchString(c.SubmitterID) {
		c.SubmitterID = ""
	}
	return c
}

// fits:这份出处能不能跟着来源 source 的歌词:Unison 自己的、ytm-rs 存在本机的(那一栏里有出自 Unison 的)、文件里写着出处的本地文件
// 和导入的歌词(lyricsCreditInFile)。来源名还没补上的(恢复备份)也留着。
func (c lyricsCreditRecord) fits(source string) bool {
	switch source {
	case "", lyricSourceUnison, ytmRsLocalLyricsSource, localFileLyricsSource, importLyricsSource:
		return true
	}
	return c.IsZero()
}

// creditAfterHandEdit:用户手改过的正文还要不要带原来的出处。还有一行跟原来一样就带着(改过的仍是那份歌词的衍生),整份换成别的
// 内容才去掉。
func creditAfterHandEdit(old lyricsCreditRecord, before, after string) lyricsCreditRecord {
	if old.IsZero() {
		return lyricsCreditRecord{}
	}
	kept := map[string]bool{}
	for _, l := range lyricsBodyLines(before) {
		kept[l] = true
	}
	for _, l := range lyricsBodyLines(after) {
		if kept[l] {
			return old
		}
	}
	return lyricsCreditRecord{}
}

// 导出的歌词文件头部里写出处的两行(lyricsFileHeader):明文带地址,拿到文件的人看得到;导入时照着读回来。
const (
	lyricsCreditFileFrom      = "[lyricsfrom:Unison "
	lyricsCreditFileSubmitter = "[submittedby:"
	unisonCuratorPrefix       = "https://" + unisonSiteHost + "/curator/"
)

// fileHeader:这份出处在歌词文件头部里的几行,没有出处时为空。
func (c lyricsCreditRecord) fileHeader() string {
	c = c.verified()
	if c.IsZero() {
		return ""
	}
	out := lyricsCreditFileFrom + c.Page + "]\n"
	switch {
	case c.Submitter == "":
	case c.SubmitterID == "":
		out += lyricsCreditFileSubmitter + c.Submitter + "]\n"
	default:
		out += lyricsCreditFileSubmitter + c.Submitter + " " + unisonCuratorPrefix + c.SubmitterID + "]\n"
	}
	return out
}

// inSongFile:写进歌曲文件的正文带上这份出处。逐行歌词写在头部(同 fileHeader),纯文字的播放器原样显示,写在末尾。App 侧
// LyricsCredit.exportLines 同一写法。
func (c lyricsCreditRecord) inSongFile(text string) string {
	c = c.verified()
	switch {
	case c.IsZero():
		return text
	case localFileLRCTimestamp.MatchString(text):
		return c.fileHeader() + text
	}
	out := strings.TrimRight(text, " \t\r\n") + "\n\nLyrics from Unison: " + c.Page
	switch {
	case c.Submitter == "":
	case c.SubmitterID == "":
		out += "\nSubmitted by " + c.Submitter
	default:
		out += "\nSubmitted by " + c.Submitter + ": " + unisonCuratorPrefix + c.SubmitterID
	}
	return out
}

// lyricsCreditPageLine:头部里「出自哪一页」那一行读成一份出处,不是这一行的 ok 为 false。
func lyricsCreditPageLine(line string) (lyricsCreditRecord, bool) {
	page, ok := strings.CutPrefix(line, lyricsCreditFileFrom)
	if !ok || !strings.HasSuffix(page, "]") {
		return lyricsCreditRecord{}, false
	}
	return lyricsCreditRecord{By: lyricsCreditUnison, Page: strings.TrimSuffix(page, "]")}, true
}

// withSubmitterLine:把头部里提交者那一行读进来,不是这一行的 ok 为 false。
func (c lyricsCreditRecord) withSubmitterLine(line string) (lyricsCreditRecord, bool) {
	who, ok := strings.CutPrefix(line, lyricsCreditFileSubmitter)
	if !ok || !strings.HasSuffix(who, "]") {
		return c, false
	}
	who = strings.TrimSuffix(who, "]")
	c.Submitter = who
	if i := strings.LastIndex(who, " "+unisonCuratorPrefix); i >= 0 {
		c.Submitter, c.SubmitterID = who[:i], who[i+1+len(unisonCuratorPrefix):]
	}
	return c, true
}

// lyricsCreditFileLines:出处那两行只在文件开头这么多行里找。
const lyricsCreditFileLines = 16

// lyricsCreditInFile:一份歌词文件(或歌曲文件里内嵌的歌词)里写着的出处(导出、写进歌曲文件时写的),没写为空。
func lyricsCreditInFile(text string) lyricsCreditRecord {
	text = strings.TrimPrefix(text, "\ufeff")
	if lyricTextIsMarkup(text) {
		var head ttmlLyricsFileHead
		if xml.Unmarshal([]byte(text), &head) != nil {
			return lyricsCreditRecord{}
		}
		return head.credit()
	}
	var credit lyricsCreditRecord
	n := 0
	for line := range strings.SplitSeq(text, "\n") {
		if n++; n > lyricsCreditFileLines {
			break
		}
		line = strings.TrimSuffix(line, "\r")
		if found, ok := lyricsCreditPageLine(line); ok && credit.IsZero() {
			credit = found
		} else if with, ok := credit.withSubmitterLine(line); ok && !credit.IsZero() {
			return with.verified()
		}
	}
	return credit.verified()
}

// setPlainLyrics 写纯文本那一栏:正文、来源、出处同进同出。
func (e *enrichEntry) setPlainLyrics(text bodyText, source string, credit lyricsCreditRecord) {
	e.PlainLyrics, e.PlainLyricsSource, e.PlainLyricsCredit = text, source, credit
}

// lyricsCreditIn:这一轮候选里来源 source 那条带的出处。
func lyricsCreditIn(scored []scoredLyricCandidateResult, source string) lyricsCreditRecord {
	for _, c := range scored {
		if c.Source == source && c.Lyrics != "" {
			return c.Credit
		}
	}
	return lyricsCreditRecord{}
}

// lendable:这条候选的词、译文、读音能不能借给别的来源的候选用。要注明出处的不借:借过去之后那一份显示不出处。
func (r *scoredLyricCandidateResult) lendable() bool { return r.Credit.IsZero() }
