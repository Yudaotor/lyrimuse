package main

import (
	"regexp"
	"strings"
	"unicode"
)

// 曲名结尾写着「出自哪部影视 / 游戏」的尾巴:「Danger Zone (From "Top Gun" Original Soundtrack)」「Shallow - From "A Star Is Born"」。
// 单曲、原声专辑、歌手自己的专辑里是同一份录音,只有这一处写法不同。App 侧 PlayCountVariants 的 isFilmSourceSubtitle /
// isGenericCueTitle 是同一套规则、同两张词表,共用样例 shared/testdata/catalog-noise-subtitles.json,两边一起改。
//
// 只认作品名带引号的写法:「(From The Vault)」「(From Me to You)」这类没有引号的分不清是出处还是歌名本身。
//
// 中文出处(「(電影《後來的我們》主題曲)」「(《步步驚心》電視劇插曲)」)同理,引号或书名号外面只许有类型、播出方和主题曲 / 插曲
// 这类说法(cjkFilm* 几张表,繁简都列),见 12 章决策 217。

var (
	// 作品名外面只许有这些词,别的词(「/ Japanese Version」「Telugu」)可能是另一份录音。
	filmSourceRe = regexp.MustCompile(`^from\s+(?:(?:` + filmSourceWords + `)\s+)*` +
		`(?:["“”„«»「」『』《》]+[^"“”„«»「」『』《》]+|['‘’]+(?:[^'‘’]|[\p{L}\p{M}]['‘’]\p{L})+)` +
		`["“”„«»「」『』《》'‘’]+(?:\s+(?:` + filmSourceWords + `))*$`)
	filmSourceVersionRe = releaseTailVersionRe

	// 比对前先去掉全部空白。
	cjkFilmSourceRe = regexp.MustCompile(`^(?:` + cjkFilmKindWords + `|` + cjkFilmQualifierWords + `)*` +
		`[` + cjkFilmQuotes + `]+[^` + cjkFilmQuotes + `]+[` + cjkFilmQuotes + `]+` +
		`(?:` + cjkFilmKindWords + `|` + cjkFilmQualifierWords + `)*(?:` + cjkFilmRoleWords + `)` +
		`(?:[/／&＆、,，·|｜和及暨]?(?:` + cjkFilmRoleWords + `))*$`)
	cjkFilmVersionRe = regexp.MustCompile(cjkFilmVersionWords)
	cjkGenericCueRe  = regexp.MustCompile(`^` + cjkGenericCuePattern + `$`)
)

const filmSourceWords = `the|original|official|motion|picture|movie|film|tv|television|series|show|anime|animated|cartoon|video|game|musical|soundtrack|ost|score|netflix|hbo|disney|season|\d+`

const (
	cjkFilmQuotes         = `"“”„«»「」『』《》〈〉<>＜＞`
	cjkFilmKindWords      = `[电電]影|影片|影[视視][剧劇]?|[电電][视視](?:[剧劇]集?|[电電]影)?|[网網][络絡路]?(?:[剧劇]集?|影集|[电電]影)|[剧劇]集|影集|[戏戲][剧劇]|偶像[网網]?[剧劇]|[古韩韓日台臺陆陸华華美泰短][装裝]?[剧劇]|微[电電]影|[纪紀][录錄][片電]|[动動][画畫漫]片?`
	cjkFilmQualifierWords = `[0-9]+|第[一二三四五六七八九十0-9]+[季部集]|netflix|hbo|disney\+?|tvb|viutv|八大|三立|[中公华華台民][视視]|壹[电電][视視]|[无無][线線綫]|[亚亞][视視洲]|[丽麗]的`
	cjkFilmRoleWords      = `(?:同名|情感|[爱愛]情|人物|主[题題]|插|片[头頭尾]|宣[传傳]|推[广廣])+[曲歌]|原[声聲][带帶]?|ost`
	// 作品名里带这些词的也不算:「(電影《X 演唱會》主題曲)」是另一份录音。
	cjkFilmVersionWords = `版|伴奏|[纯純]音[乐樂]|[现現][场場]|演唱[会會]|不插[电電]`
	// 中文配乐曲目的通用叫法,拼起来写的(「電影主題曲」「片尾音樂」)也算。
	cjkGenericCuePattern = `(?:[电電]影|[电電][视視][剧劇]|同名|情感|[爱愛]情|片[头頭尾]|插|宣[传傳]|推[广廣]|主[题題]|[开開结結][场場尾]|[终終尾])*(?:主[题題]|[曲歌]|音[乐樂]|配[乐樂]|原[声聲])`
)

// genericCueTitleWords:配乐曲目的通用叫法。曲名只由这些词(和编号)组成时出处不能剥,剥了不同影片的主题曲会并成一首:
// 「Main Theme (From "Jaws")」「Main Theme (From "Psycho")」。
var genericCueTitleWords = map[string]bool{
	"the": true, "a": true, "main": true, "love": true, "end": true, "ending": true, "opening": true, "closing": true,
	"original": true, "title": true, "titles": true, "credit": true, "credits": true, "theme": true, "themes": true,
	"song": true, "track": true, "music": true, "score": true, "soundtrack": true, "bgm": true, "trailer": true,
	"suite": true, "overture": true, "prelude": true, "prologue": true, "epilogue": true, "intro": true,
	"introduction": true, "outro": true, "interlude": true, "finale": true, "medley": true, "reprise": true,
	"and": true, "from": true, "part": true, "pt": true, "no": true, "ii": true, "iii": true, "iv": true,
	"tema": true, "principal": true, "principale": true, "amor": true, "amore": true, "de": true, "d": true, "di": true,
	"thème": true, "générique": true,
	"テーマ": true, "メインテーマ": true, "オープニング": true, "エンディング": true, "主題歌": true, "主题歌": true,
	"主題曲": true, "主题曲": true, "片頭曲": true, "片头曲": true, "片尾曲": true, "插曲": true, "序曲": true,
}

// isFilmSourceSubtitle:副题是带引号的影视 / 游戏出处,而且里面没有版本词。能不能剥还要看剥完剩下什么,见 strippableSubtitle。
func isFilmSourceSubtitle(sub string) bool {
	s := strings.ToLower(strings.TrimSpace(cleanMediaTag(sub)))
	return (strings.HasPrefix(s, "from") && filmSourceRe.MatchString(s) || isCJKFilmSource(s)) && !filmSourceVersionRe.MatchString(s)
}

// isCJKFilmSource:小写后的副题是中文影视出处。英文版本词由 isFilmSourceSubtitle 另外挡。
func isCJKFilmSource(s string) bool {
	if !strings.ContainsAny(s, cjkFilmQuotes) {
		return false
	}
	s = strings.Join(strings.Fields(s), "")
	return cjkFilmSourceRe.MatchString(s) && !cjkFilmVersionRe.MatchString(s)
}

// isGenericCueTitle:曲名主体(第一个括号或两侧带空白的破折号之前那段)只由配乐的通用叫法和编号组成。后面跟着的编制、客串
// 说明不算:「Main Theme (Piano)」照样是通用叫法。
func isGenericCueTitle(title string) bool {
	head := strings.ToLower(strings.TrimSpace(title))
	if i := strings.IndexAny(head, "([（【"); i > 0 {
		head = head[:i]
	}
	if loc := songDashSuffixRe.FindStringIndex(head); loc != nil && loc[0] > 0 {
		head = head[:loc[0]]
	}
	generic := false
	for _, w := range strings.FieldsFunc(head, func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsNumber(r) && !unicode.IsMark(r)
	}) {
		if strings.IndexFunc(w, func(r rune) bool { return !unicode.IsNumber(r) }) < 0 {
			continue
		}
		if !genericCueTitleWords[w] && !cjkGenericCueRe.MatchString(w) {
			return false
		}
		generic = true
	}
	return generic
}

// strippableSubtitle:base 后面挂的副题 sub 是不是同一份录音的写法差异、剥掉不会并错。
func strippableSubtitle(base, sub string) bool {
	return isCatalogNoiseSubtitle(sub) || (isFilmSourceSubtitle(sub) && !isGenericCueTitle(base))
}

// cutFilmSourceTail 剥掉结尾的一处影视出处(括号式、破折号式),连同它从哪一版口径起才认得(lastfmCatalogTailVersion 的
// 取值);没有、或者剥了会并错时返回 0。
func cutFilmSourceTail(title string) (string, int) {
	base, sub := "", ""
	if m := catalogSubtitleTrailingRe.FindStringSubmatchIndex(title); m != nil {
		base, sub = strings.TrimSpace(title[:m[0]]), title[m[2]:m[3]]
	} else if b, s, ok := songDashSplit(title); ok {
		base, sub = b, s
	}
	if base == "" || !isFilmSourceSubtitle(sub) || isGenericCueTitle(base) {
		return "", 0
	}
	if isCJKFilmSource(strings.ToLower(cleanMediaTag(sub))) {
		return base, lastfmCatalogCJKFilmTailVersion
	}
	return base, lastfmCatalogFilmTailVersion
}

// withoutFilmSourceTail 剥掉结尾的影视出处,没有就原样返回。
func withoutFilmSourceTail(title string) string {
	if base, version := cutFilmSourceTail(title); version > 0 {
		return base
	}
	return title
}
