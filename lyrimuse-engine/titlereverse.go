package main

import (
	"context"
	"log"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"
)

// titleReverseLookup:标题反查轮的「查出更正后的曲名」这一步 —— 同专辑曲目表、歌手泛搜、Apple 原产地商店三路反查,
// 挑出更正后的曲名、来路(retryMethod,同时是查询原因)和用哪个署名去查。都没查到返回空。samples 是
// lyricSamplesForStorefront(results),原产地商店那一路拿它核对是不是同一首;isrc 是这条录音的 ISRC
// (trustedRecordingISRC),区服遍历给不出原产地曲名时拿它查;chinese 是「这首是中文歌」的线索(titleReverseSungInChinese),
// 判拼音曲名的读音时用(pinyinTitleContradicts)。
//
// 曲名里自带正式写法的两种形状直接改写、不联网反查,也不再走后面三路:「歌手『歌名』」取引号里的歌名
// (quotedSongAfterArtist),「English Name 中文名」这种英文在前的双语曲名取中文那段(bilingualTitleHanPart)。
// 见 09 章决策 189。
//
// 同专辑曲目表、歌手泛搜和第四条按歌词搜问的都是网易云:它在设置里关着时这三路都不问(lyricSourceBorrowAllowed),
// 只剩上面两种改写和 Apple 原产地商店那一路。见 09 章决策 478。
func titleReverseLookup(ctx context.Context, artist, title, album string, durationSecs float64, samples []string, isrc string, chinese bool) (correctedTitle, retryMethod, titleArtist string) {
	if song := quotedSongAfterArtist(artist, title); song != "" {
		log.Printf("lyrics: title-reverse-lookup: quoted song %q in title %q -> corrected=%q", song, title, song)
		return song, lyricQueryReasonTitleSplit, artist
	}
	if part := bilingualTitleHanPart(artist, title); part != "" {
		log.Printf("lyrics: title-reverse-lookup: bilingual title %q -> corrected=%q", title, part)
		return part, lyricQueryReasonTitleBilingual, artist
	}
	// 网易云关着时署名的别名也不查:只有它那三路用得上。
	neteaseOn := lyricSourceBorrowAllowed(ctx, lyricSourceNetease, sourceBorrowTitleReverse)
	var titleArtists []string
	if neteaseOn {
		titleArtists = titleReverseArtists(ctx, artist)
	}
	// 两条反查都跑、比谁的时长误差更小 —— **不是**"哪个先成功就用哪个"。两条各自都有
	// 例子证明"我更准、对方错":
	//   ①「Love Love Love」= 方大同《爱爱爱》,本地专辑标"This Love"——retryTitleFromAlbum
	//     在这张(名字对得上、收的却不是目标录音的)专辑里找到《春风吹 (Live)》,时长凑巧
	//     也在容差内,却是完全不相干的另一首歌;retryTitleFromArtistSearch 反而在泛搜结果
	//     第一条就搜到真正对的《爱爱爱》,时长分毫不差(0.266s)。
	//   ②「Singer and Model」= 方大同《歌手与模特儿》——两个标题连一个字/一个音都不共享,
	//     retryTitleFromArtistSearch 的泛搜排名前 30 里压根摸不到它(NetEase 的相关性排序
	//     找不到任何文字关联),只有 retryTitleFromAlbum 直接浏览专辑全部曲目才找得到(时长
	//     误差仅 0.0005s);而泛搜矬出一个时长凑巧接近的《Sorry》(误差 0.946s,明显更松),
	//     字面上跟"Singer and Model"毫无关系。
	// 谁先跑、谁的结果就被无条件采纳,必然在另一个案例上出错——只能都跑一遍,拿误差更小
	// 的那个(diff 越小说明这次时长匹配的把握越大),两个都没找到才算这轮兜底失败。同一个
	// 原则再多套一层:每种反查各自也拿原串/别名都试一遍,不预先假定哪个是网易云认的写法。
	var albumTitle, searchTitle, albumWinArtist, searchWinArtist string
	var albumDiff, searchDiff float64
	var albumOK, albumTitleBacked, searchOK bool
	for _, ta := range titleArtists {
		// 近似标题命中(titleBacked)压过纯时长命中,同档再比 diff。
		if t, d, backed, ok := titleReverseAlbumSearch(ctx, ta, album, title, durationSecs); ok &&
			(!albumOK || (backed && !albumTitleBacked) || (backed == albumTitleBacked && d < albumDiff)) {
			albumTitle, albumDiff, albumOK, albumTitleBacked, albumWinArtist = t, d, true, backed, ta
		}
		if t, d, ok := titleReverseArtistSearch(ctx, ta, title, durationSecs); ok && (!searchOK || d < searchDiff) {
			searchTitle, searchDiff, searchOK, searchWinArtist = t, d, true, ta
		}
	}
	// 泛搜只凭时长挑:挑出来的曲名跟本地曲名明摆着是两首歌时不用它(见 titleSearchContradicts、pinyinTitleContradicts)。
	if searchOK && titleSearchContradicts(title, album, searchTitle) {
		log.Printf("lyrics: title-reverse-lookup: artist search picked %q for %q by duration only, but the titles share no word; not using it", searchTitle, title)
		searchOK = false
	}
	if searchOK && titleSearchHanContradicts(artist, title, album, searchTitle) {
		log.Printf("lyrics: title-reverse-lookup: artist search picked %q for %q by duration only, but the titles share no character; not using it", searchTitle, title)
		searchOK = false
	}
	if searchOK && pinyinTitleContradicts(title, album, searchTitle, chinese) {
		log.Printf("lyrics: title-reverse-lookup: artist search picked %q for pinyin title %q by duration only, but it does not read that way; not using it", searchTitle, title)
		searchOK = false
	}
	// 歌名写明是翻唱:按时长挑出来的多半是这位歌手翻唱的另一首,只凭时长的两路都不用(专辑曲目表里有近似歌名佐证的照用)。
	if titleMarkedCover(title) {
		if searchOK {
			log.Printf("lyrics: title-reverse-lookup: %q is marked as a cover; not using artist search pick %q chosen by duration only", title, searchTitle)
			searchOK = false
		}
		if albumOK && !albumTitleBacked {
			log.Printf("lyrics: title-reverse-lookup: %q is marked as a cover; not using album track %q chosen by duration only", title, albumTitle)
			albumOK = false
		}
	}
	// 专辑曲目表那一路没有近似标题佐证、只凭时长挑的,同样过读音这一关和「明摆着两首歌」这一关。
	if albumOK && !albumTitleBacked && pinyinTitleContradicts(title, album, albumTitle, chinese) {
		log.Printf("lyrics: title-reverse-lookup: album track %q picked for pinyin title %q by duration only, but it does not read that way; not using it", albumTitle, title)
		albumOK = false
	}
	if albumOK && !albumTitleBacked && albumPickTitleContradicts(title, album, albumTitle) {
		log.Printf("lyrics: title-reverse-lookup: album track %q picked for %q by duration only, but the titles share no word; not using it", albumTitle, title)
		albumOK = false
	}
	// 第三条路:Apple 原产地商店的规范曲名。上面两条**都拿本地标题当输入**
	// (retryTitleFromAlbum 拿它核对时长、retryTitleFromArtistSearch 直接把它拼进搜索词),
	// 本地标题本身就是罗马字时它们结构上够不到 —— 死结的完整说明见
	// appleStorefrontCanonicalTitle 头注(Mrs. GREEN APPLE《クスシキ》那次)。
	// 区服遍历不额外打请求(别名轮那边 appleStorefrontArtistIdentities 本来就要遍历这些商店);它按专辑名定位,
	// 专辑名也是罗马字的单曲 / EP 常定位不到,这时按 ISRC 在原产地商店的 Apple Music 曲库里查(originTitleByISRC,
	// 多一次曲库请求)。只认去掉括号部分之后换了文字的(crossScriptBase)。
	storefrontTitle := titleReverseOriginTitle(ctx, artist, title, album, durationSecs, samples, isrc)
	storefrontOK := storefrontTitle != ""
	// 第四条路:按歌词搜(titlelyrics.go)。只在前三条都没查到时问,最多多两次网易云请求。
	var lyricTitle string
	var lyricDiff float64
	lyricOK := false

	switch {
	// 跨文字系统的改写(罗马字 KUSUSHIKI → 假名「クスシキ」、US 的「情勝策略」→ JP 的
	// 「ハッピーエンド」)排在最前:这正是另两条够不到的那个形状,而且它的证据是**专辑级**的
	// ——先按专辑名精确定位到 collectionId、再在那张专辑的曲目表里按时长 + 跨文字系统对上
	// 这一条录音(appleStorefrontTrackMatches)——或者是录音级的 ISRC,比网易云那两条模糊搜索出来的硬。
	case storefrontOK:
		correctedTitle, retryMethod, titleArtist = storefrontTitle, lyricQueryReasonTitleStorefront, artist
	// 专辑曲目表里有跟本地标题近似的那首:文字证据压过泛搜的纯时长命中,不比 diff。
	case albumOK && albumTitleBacked:
		correctedTitle, retryMethod, titleArtist = albumTitle, "title-from-album", albumWinArtist
	case albumOK && (!searchOK || albumDiff <= searchDiff):
		correctedTitle, retryMethod, titleArtist = albumTitle, "title-from-album", albumWinArtist
	case searchOK:
		correctedTitle, retryMethod, titleArtist = searchTitle, "title-from-artist-search", searchWinArtist
	case !neteaseOn:
		// 按歌词搜问的也是网易云。
	default:
		var lyricArtist string
		lyricTitle, lyricArtist, lyricDiff, lyricOK = titleReverseLyricSearch(ctx, titleArtists, samples, durationSecs)
		if lyricOK && lyricSearchTitleContradicts(title, album, lyricTitle, chinese) {
			log.Printf("lyrics: title-reverse-lookup: lyric search picked %q for %q, but the titles name another song; not using it", lyricTitle, title)
			lyricOK = false
		}
		if lyricOK {
			correctedTitle, retryMethod, titleArtist = lyricTitle, lyricQueryReasonTitleLyrics, lyricArtist
		}
	}
	log.Printf("lyrics: title-reverse-lookup: titleArtists=%v albumTitle=%q albumDiff=%v albumOK=%v albumTitleBacked=%v albumWinArtist=%q searchTitle=%q searchDiff=%v searchOK=%v searchWinArtist=%q storefrontTitle=%q storefrontOK=%v lyricTitle=%q lyricDiff=%v lyricOK=%v -> corrected=%q method=%q titleArtist=%q",
		titleArtists, albumTitle, albumDiff, albumOK, albumTitleBacked, albumWinArtist, searchTitle, searchDiff, searchOK, searchWinArtist, storefrontTitle, storefrontOK, lyricTitle, lyricDiff, lyricOK, correctedTitle, retryMethod, titleArtist)
	return correctedTitle, retryMethod, titleArtist
}

// titleReverseSungInChinese:标题反查判拼音曲名读音时「这首是中文歌」的线索 —— 这一轮已被认可(分数 >= 0)的候选里前三份正文
// 以汉字为主、没有假名(dominantScript),或者这条录音的 ISRC 登记在中国大陆、台湾、香港。被判负分的候选常是别的歌,不算。
func titleReverseSungInChinese(results []scoredLyricCandidateResult, isrc string) bool {
	if c := normalizeISRC(isrc); c != "" {
		switch c[:2] {
		case "CN", "TW", "HK":
			return true
		}
	}
	var b strings.Builder
	n := 0
	for _, r := range results {
		if r.Score < 0 || r.Lyrics == "" {
			continue
		}
		b.WriteString(r.Lyrics)
		b.WriteByte('\n')
		if n++; n >= 3 {
			break
		}
	}
	return dominantScript(b.String()) == scriptHan
}

// titleReverseSpec:救急时提前跑的标题反查(反查 + 用更正后的曲名查一轮),跟救急别名轮同时进行。
// 首轮全空、别名也救不回来的歌,最后都要走到标题反查,原来它排在别名轮之后串行,查不到歌词的歌要多等这一整段。
//
// 走到标题反查那一步时,只有歌词样本(lyricSamplesForStorefront)跟提前跑时一模一样才采用它的结果 ——
// 反查的判断只吃曲名 / 专辑 / 时长 / 署名和这份样本,样本一样,提前跑与当场跑就是同一个结论;
// 别名轮救回了歌词、样本变了,就丢掉它当场重跑。提前跑的那一轮不推流式进度(同 rescuefanout.go 的理由)。
// 见 09 章决策 102 第七批。
type titleReverseSpec struct {
	samples []string
	chinese bool
	done    chan struct{}
	cancel  context.CancelFunc

	corrected, method, artist string
	fetched                   bool
	ne                        neteaseInfo
	results                   []scoredLyricCandidateResult
}

// titleReverseAliases:取一个署名的别名(retryArtistIdentities)。单测换成假的。
var titleReverseAliases = retryArtistIdentities

// titleReverseArtistSearch:歌手泛搜那一路(retryTitleFromArtistSearchDetailed)。单测换成假的。
var titleReverseArtistSearch = retryTitleFromArtistSearchDetailed

// titleReverseAlbumSearch:同专辑曲目表那一路(retryTitleFromAlbumDetailed)。单测换成假的。
var titleReverseAlbumSearch = retryTitleFromAlbumDetailed

// titleReverseLyricSearch:按歌词搜那一路(retryTitleFromLyricSearchDetailed)。单测换成假的。
var titleReverseLyricSearch = retryTitleFromLyricSearchDetailed

// titleSearchContradicts:只凭时长挑出来的曲名 found(歌手泛搜、同专辑曲目表没有近似歌名佐证的那一条)跟本地曲名 title
// 是不是明摆着两首歌 —— 两边去掉括号段后写的是同一种按空格分词的字母文字(titleSearchShareAlphabet:拉丁、西里尔、希腊、
// 希伯来、阿拉伯字母),
// 却一个词都不共享(titleSearchWords;一个词是另一个的前缀、且不短于 4 个字母也算共享;去掉空格标点后一边含另一边、或者
// 去掉虚词后连起来的编辑相似度不低于 titleSearchSpellingMinSimilarity 也算)。一边只用拉丁字母、另一边只用西里尔或希腊字母的,
// 按辅音骨架比读音(titleSearchCrossScriptSkeletons),骨架的编辑相似度不到 titleSearchSkeletonMinSimilarity 算两首歌,
// 转写(「Грустный дэнс」对「Grustnyj dens」)骨架相同。一边去掉虚词、单字母后一个词都不剩的(「My」「4×4×U」),两边都按全部的词
// 比(titleSearchTokens),不当成判不了;这时有一边带星号(脏字打码,「F*****Y」对「****BOY」)的比不出来,不算。本地专辑名里
// 就有 found 时不算:换歌那一拍播放器还报着上一首的曲名、专辑和时长已经是这一首,单曲的专辑名常常就是曲名。found 整个是一串
// ISRC 的(源把编号填进了歌名)不算。有一边带汉字、假名、谚文的(英文名对中文原名、罗马字对假名)这里判不了,不算;希伯来、
// 阿拉伯字母对拉丁字母的转写也不按读音比,不算。
// 见 09 章决策 215、450、452、462、472。
func titleSearchContradicts(title, album, found string) bool {
	local, cand := stripParens(cleanMediaTag(title)), stripParens(found)
	ws, crossScript := titleSearchCrossScript(local, cand)
	if !crossScript && !titleSearchShareAlphabet(local, cand) || normalizeISRC(cand) != "" {
		return false
	}
	nl, nc := normLoose(local), normLoose(cand)
	if nl == "" || nc == "" || strings.Contains(nl, nc) || strings.Contains(nc, nl) {
		return false
	}
	if na := normLoose(album); na != "" && strings.Contains(na, nc) {
		return false
	}
	if crossScript {
		a, b := titleSearchCrossScriptSkeletons(local, cand, ws)
		return a != "" && b != "" && runeSimilarity(a, b) < titleSearchSkeletonMinSimilarity
	}
	lw, cw := titleSearchWords(local), titleSearchWords(cand)
	if len(lw) == 0 || len(cw) == 0 {
		if strings.ContainsRune(local+cand, '*') {
			return false
		}
		lw, cw = titleSearchTokens(local, true), titleSearchTokens(cand, true)
	}
	if len(lw) == 0 || len(cw) == 0 || runeSimilarity(strings.Join(lw, ""), strings.Join(cw, "")) >= titleSearchSpellingMinSimilarity {
		return false
	}
	for _, a := range lw {
		for _, b := range cw {
			if a == b || (utf8.RuneCountInString(a) >= 4 && strings.HasPrefix(b, a)) || (utf8.RuneCountInString(b) >= 4 && strings.HasPrefix(a, b)) {
				return false
			}
		}
	}
	return true
}

// albumPickTitleContradicts:同一张专辑里只凭时长挑出的曲名 found 跟本地曲名明摆着两首歌(titleSearchContradicts)。本地曲名
// 就是专辑名(appleAlbumIsJustTheTitle)时不算:那张专辑在源里没有这个名字的曲目、却有一首时长对得上的,多半是播放器把专辑名
// 填进了曲名。只给专辑钉着的几路用(同专辑曲目表、QQ / 酷狗后备闸里只凭专辑和时长那一档),歌手泛搜挑出的曲目不在这张
// 专辑里,不豁免。见 09 章决策 452。
func albumPickTitleContradicts(title, album, found string) bool {
	if appleAlbumIsJustTheTitle(album, title) || appleAlbumIsJustTheTitle(album, stripParens(cleanMediaTag(title))) {
		return false
	}
	return titleSearchContradicts(title, album, found)
}

// titleMarkedCover:歌名写明是翻唱 —— 限定词位置(括号里、最后一个「 - 」之后)有 cover 这个词或「翻唱」「翻自」「カバー」「커버」,
// 或者任何位置有「covered by」。整个歌名里找 cover 会把「Cover Me」「Take Cover」这种歌名本身算进去。见 09 章决策 319。
func titleMarkedCover(title string) bool {
	// 按词认「covered by」:找子串会把「Rediscovered By You」算进去。不用 titleSearchWords,它把 by 当停用词去掉了。
	words := strings.FieldsFunc(strings.ToLower(title), func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) })
	for i := 0; i+1 < len(words); i++ {
		if words[i] == "covered" && words[i+1] == "by" {
			return true
		}
	}
	for _, seg := range titleQualifierSegments(title) {
		if words := titleSearchWords(seg); slices.Contains(words, "cover") || slices.Contains(words, "covered") {
			return true
		}
		for _, w := range []string{"翻唱", "翻自", "カバー", "커버"} {
			if strings.Contains(seg, w) {
				return true
			}
		}
	}
	return false
}

// latinOnlyLetters:s 里有拉丁字母、没有别的文字的字母。
func latinOnlyLetters(s string) bool {
	scripts, ok := titleSearchAlphabetsOf(s)
	return ok && len(scripts) == 1 && scripts[0] == unicode.Latin
}

// titleSearchSkeletonMinSimilarity:titleSearchContradicts 里拉丁字母对西里尔 / 希腊字母的两个曲名,辅音骨架的编辑相似度
// (runeSimilarity)到这个数算同一个歌名的转写。见 09 章决策 452。
const titleSearchSkeletonMinSimilarity = 0.5

// titleSearchCrossScript:一边只用拉丁字母、另一边只用西里尔或希腊字母(titleSearchAlphabetsOf)时返回后者那套文字。
func titleSearchCrossScript(a, b string) (writingSystem, bool) {
	sa, okA := titleSearchAlphabetsOf(a)
	sb, okB := titleSearchAlphabetsOf(b)
	if !okA || !okB || len(sa) != 1 || len(sb) != 1 || sa[0] == sb[0] {
		return wsNone, false
	}
	other := sb[0]
	if other == unicode.Latin {
		other = sa[0]
	} else if sa[0] != unicode.Latin {
		return wsNone, false
	}
	switch other {
	case unicode.Greek:
		return wsGreek, true
	case unicode.Cyrillic:
		return wsCyrillic, true
	}
	return wsNone, false
}

// titleSearchCrossScriptSkeletons:titleSearchCrossScript 认出的两个曲名各自折成辅音骨架(原文那边 nativeSkeleton、拉丁字母那边
// 按 ws 的转写习惯 latinSkeleton,同转写比对),去掉词间空格,按 a、b 的顺序返回。
func titleSearchCrossScriptSkeletons(a, b string, ws writingSystem) (string, string) {
	skeleton := func(s string) string {
		var parts []string
		if latinOnlyLetters(s) {
			parts = latinSkeleton(s, ws)
		} else {
			parts = nativeSkeleton(s, ws)
		}
		return strings.ReplaceAll(strings.Join(parts, ""), " ", "")
	}
	return skeleton(a), skeleton(b)
}

// titleSearchSpellingMinSimilarity:titleSearchContradicts 里两个曲名的词(titleSearchWords,去掉了虚词)连起来的编辑相似度
// (runeSimilarity)到这个数就当同一个歌名的不同拼法(同一个外文歌名的两种拉丁转写),不算两首歌。别拿带虚词的整串比:
// 只共享一个冠词的两个短歌名就能到 0.5。见 09 章决策 450。
const titleSearchSpellingMinSimilarity = 0.5

// titleSearchAlphabets:titleSearchContradicts 按词比的文字 —— 词与词之间用空格隔开,两个曲名一个词都不共享就是两首歌。
// 希伯来、阿拉伯字母只跟同一种文字比(titleSearchCrossScript 只认拉丁对西里尔 / 希腊)。见 09 章决策 462。
var titleSearchAlphabets = []*unicode.RangeTable{unicode.Latin, unicode.Cyrillic, unicode.Greek, unicode.Hebrew, unicode.Arabic}

// titleSearchAlphabetsOf:s 里的字母用了 titleSearchAlphabets 里的哪几种文字(按 titleSearchAlphabets 的顺序)。有别的文字的
// 字母(汉字、假名、谚文……)或者一个字母都没有时 ok 为 false。
func titleSearchAlphabetsOf(s string) (scripts []*unicode.RangeTable, ok bool) {
	for _, r := range s {
		if !unicode.IsLetter(r) {
			continue
		}
		i := slices.IndexFunc(titleSearchAlphabets, func(t *unicode.RangeTable) bool { return unicode.Is(t, r) })
		if i < 0 {
			return nil, false
		}
		if !slices.Contains(scripts, titleSearchAlphabets[i]) {
			scripts = append(scripts, titleSearchAlphabets[i])
		}
	}
	return scripts, len(scripts) > 0
}

// titleSearchShareAlphabet:两个曲名都只用 titleSearchAlphabets 里的字母,其中一边只用一种,另一边也用了这一种。
// 「原文 | 转写」这种两种文字并列的,对只写原文那种文字的曲名照样能比;两边各用一种不同的文字
// (罗马字对西里尔字母)是同一首歌换了写法,不算。
func titleSearchShareAlphabet(a, b string) bool {
	sa, okA := titleSearchAlphabetsOf(a)
	sb, okB := titleSearchAlphabetsOf(b)
	if !okA || !okB {
		return false
	}
	if len(sa) == 1 && slices.Contains(sb, sa[0]) {
		return true
	}
	return len(sb) == 1 && slices.Contains(sa, sb[0])
}

// titleSearchWords:曲名切成小写、去变音的词,丢掉单字母和虚词(titleSearchStopWords)。
func titleSearchWords(s string) []string { return titleSearchTokens(s, false) }

// titleSearchTokens:曲名切成小写、去变音的词;all 为假时丢掉单字母和虚词(titleSearchStopWords)。组合附加符号(希伯来文的点符、
// 阿拉伯文的短元音符)先去掉:它们不算字母,留着会把一个词从中间切开。
func titleSearchTokens(s string, all bool) []string {
	s = strings.Map(func(r rune) rune {
		if unicode.Is(unicode.Mn, r) {
			return -1
		}
		return r
	}, s)
	var out []string
	for _, w := range strings.FieldsFunc(foldDiacritics(strings.ToLower(s)), func(r rune) bool {
		return !unicode.IsLetter(r) && !unicode.IsDigit(r)
	}) {
		if all || len([]rune(w)) >= 2 && !titleSearchStopWords[w] {
			out = append(out, w)
		}
	}
	return out
}

// titleSearchStopWords:两个曲名只共享这些词不算共享。
var titleSearchStopWords = map[string]bool{
	"the": true, "an": true, "of": true, "in": true, "on": true, "at": true, "to": true, "and": true, "or": true,
	"for": true, "with": true, "by": true, "from": true, "feat": true, "ft": true, "featuring": true, "vs": true,
	"my": true, "me": true, "you": true, "your": true, "it": true, "is": true, "be": true, "we": true,
	"de": true, "la": true, "el": true, "le": true, "les": true, "los": true, "las": true, "di": true, "da": true,
	"du": true, "des": true, "un": true, "une": true,
	"на": true, "не": true, "за": true, "по": true, "до": true, "от": true, "из": true, "та": true, "ты": true, "мы": true,
}

// titleReverseArtists:标题反查拿哪几个署名去查 —— 原串和它的头一个别名;多人合唱、feat. 署名时再加首歌手和首歌手的头一个
// 别名(lyricPrimaryQueryArtist:「Khalil Fong feat. Hanggai」原串和它的别名都查不到,「Khalil Fong」的别名「方大同」才按时长
// 反查出《醉》)。按这个顺序去重。见 09 章决策 205。
func titleReverseArtists(ctx context.Context, artist string) []string {
	var out []string
	seen := map[string]bool{}
	add := func(s string) {
		if k := normLoose(s); k != "" && !seen[k] {
			seen[k] = true
			out = append(out, s)
		}
	}
	addWithAlias := func(s string) {
		add(s)
		if aliases := titleReverseAliases(ctx, s); len(aliases) > 0 {
			add(aliases[0])
		}
	}
	addWithAlias(artist)
	if primary := lyricPrimaryQueryArtist(artist); primary != "" {
		addWithAlias(primary)
	}
	if len(out) == 0 {
		out = append(out, artist)
	}
	return out
}

// bilingualTitleHanPart:曲名是整齐的两段 —— 前一段拉丁字母、后一段汉字,空格隔开 —— 时返回汉字那段,否则返回空串。
// 拉丁段只有字母和词内标点、至少两个字母、不是版本词,最后一个词不是合作署名词(feat. / with / x …);
// 汉字段至少两个汉字、不是歌手名。带括号、引号、破折号、斜杠、数字的曲名一律不认。
// 中文在前的不认:那种形状里英文常是整句曲名的一部分。见 09 章决策 189。
func bilingualTitleHanPart(artist, title string) string {
	_, han := bilingualTitleParts(artist, title)
	return han
}

// bilingualTitleParts 同 bilingualTitleHanPart,另外返回拉丁字母那段;认不出时两段都是空串。
func bilingualTitleParts(artist, title string) (latinPart, hanPart string) {
	t := cleanMediaTag(title)
	if t == "" || strings.ContainsAny(t, bilingualTitleRejectRunes) {
		return "", ""
	}
	fields := strings.Fields(t)
	kinds := make([]bool, len(fields)) // true = 汉字段的词
	switches := 0
	for i, f := range fields {
		switch {
		case bilingualLatinWord(f):
		case bilingualHanWord(f):
			kinds[i] = true
		default:
			return "", ""
		}
		if i > 0 && kinds[i] != kinds[i-1] {
			switches++
		}
	}
	if switches != 1 || kinds[0] {
		return "", ""
	}
	var latin, han []string
	for i, f := range fields {
		if kinds[i] {
			han = append(han, f)
		} else {
			latin = append(latin, f)
		}
	}
	if bilingualCreditWords[strings.ToLower(strings.Trim(latin[len(latin)-1], ".,"))] {
		return "", ""
	}
	latinPart, hanPart = strings.Join(latin, " "), strings.Join(han, " ")
	if countRunes(latinPart, isASCIILetter) < 2 || countRunes(hanPart, isHanRune) < 2 ||
		len(titleVersionTags("("+latinPart+")")) > 0 || normLoose(hanPart) == normLoose(cleanMediaTag(artist)) {
		return "", ""
	}
	return latinPart, hanPart
}

const bilingualTitleRejectRunes = "()（）[]［］【】{}<>《》〈〉「」『』\"“”-–—/／|｜:：0123456789０１２３４５６７８９"

// bilingualCreditWords:拉丁段以它结尾时汉字段是署名(「… feat. 某某」),不是曲名的另一种写法。
var bilingualCreditWords = map[string]bool{
	"feat": true, "ft": true, "featuring": true, "with": true, "x": true, "vs": true, "by": true, "prod": true, "and": true, "&": true,
}

// bilingualLatinWord:拉丁段的一个词 —— ASCII 字母,夹着撇号、句点、逗号、感叹号、问号、&。
func bilingualLatinWord(f string) bool {
	letters := 0
	for _, r := range f {
		switch {
		case isASCIILetter(r):
			letters++
		case strings.ContainsRune("'’.,!?&", r):
		default:
			return false
		}
	}
	return letters > 0 || f == "&"
}

// bilingualHanWord:汉字段的一个词 —— 汉字、假名、长音符、间隔号和中文标点,至少一个汉字。
func bilingualHanWord(f string) bool {
	has := false
	for _, r := range f {
		switch {
		case isHanRune(r):
			has = true
		case unicode.In(r, unicode.Hiragana, unicode.Katakana), strings.ContainsRune("ー・·，、！？。…～", r):
		default:
			return false
		}
	}
	return has
}

func isHanRune(r rune) bool { return unicode.Is(unicode.Han, r) }

func countRunes(s string, f func(rune) bool) int {
	n := 0
	for _, r := range s {
		if f(r) {
			n++
		}
	}
	return n
}

func startTitleReverseSpec(ctx context.Context, artist, title, album string, durationSecs float64, samples []string, isrc string, chinese bool) *titleReverseSpec {
	c, cancel := context.WithCancel(ctx)
	s := &titleReverseSpec{samples: samples, chinese: chinese, done: make(chan struct{}), cancel: cancel}
	go func() {
		defer close(s.done)
		s.corrected, s.method, s.artist = titleReverseLookup(c, artist, title, album, durationSecs, samples, isrc, chinese)
		if s.corrected != "" && normLoose(s.corrected) != normLoose(title) {
			s.ne, s.results = fetchScoredLyricCandidatesStreaming(withLyricQueryReason(c, s.method), s.artist, s.corrected, album, durationSecs, nil)
			s.fetched = c.Err() == nil
		}
	}()
	return s
}

// take:样本、中文歌线索都跟提前跑时一样就等它跑完、返回它;不一样(或根本没提前跑)返回 nil,并取消它。
func (s *titleReverseSpec) take(samples []string, chinese bool) *titleReverseSpec {
	if s == nil {
		return nil
	}
	if !slices.Equal(s.samples, samples) || s.chinese != chinese {
		s.cancel()
		return nil
	}
	<-s.done
	return s
}

func (s *titleReverseSpec) stop() {
	if s != nil {
		s.cancel()
	}
}
