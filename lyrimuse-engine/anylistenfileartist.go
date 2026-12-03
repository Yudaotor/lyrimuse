package main

import (
	"path/filepath"
	"strings"
	"unicode"
	"unicode/utf8"
)

// any-listen 0.10.1 放单个歌手的本机文件时报空歌手,App 按文件标签补(AnyListenPlayerInfo.fileArtist),引擎补待播那几首
// (anyListenQueueRow.upcoming)。两边补出来的必须逐字相同,不然开唱时预取存下的键对不上、开播再解析一轮。App 读标签走
// AudioToolbox:ID3 编码 0 的那一栏一律按 Latin-1 解,再按 PlayerTitleSplit.repairingCJKMojibake 还原 GBK / Big5 乱码(只看歌手
// 这一栏,哪种编码的帧、有没有歌名都一样)、按 RepeatedTagValues 把「乱码;正文」收成一份。这里照同一套走。
// 夹具在 testdata/anylisten/file-artist.json,Go 和 selftest 两边各跑一遍。见 02 章决策 331、333。

// any-listen 加本机文件时不解析标签(队列那条歌名是文件名、没有专辑),开播时才按 parseFileMetadata 解析、报解析出的歌名专辑。
// 待播那几首照它的解析规则先算出来(anyListenParsedName),开唱时预取存的键才跟开播时的对得上。它用 music-metadata 读标签,
// 读法见 localFileTags 的 title / album。见 02 章决策 334。

// anyListenParsedName:any-listen 开播时解析这个文件后报的歌名、专辑,照它的 parseFileMetadata:歌名去掉首尾空白(JS 的 trim),
// 像乱码的(anyListenLikelyGarbage)按没有算、专辑也不要;没有歌名用去掉扩展名的文件名。标签解法猜不准(nameUndecodable)、
// 格式不在 anyListenParsesLikeUs 里时 known 为假。
func anyListenParsedName(path string, t localFileTags) (title, album string, known bool) {
	if t.nameUndecodable || !anyListenParsesLikeUs(path) {
		return "", "", false
	}
	title = jsTrimSpace(t.title)
	garbage := anyListenLikelyGarbage(title)
	if garbage {
		title = ""
	} else {
		album = jsTrimSpace(t.album)
	}
	if title == "" {
		title = nodeBaseName(path)
	}
	return title, album, true
}

// anyListenParsesLikeUs:readLocalFileTags 读的歌名专辑跟 music-metadata 是同一处的格式。WAV 不算:它另读 RIFF 的 INFO 块,
// readLocalFileTags 只读嵌着的 ID3。
func anyListenParsesLikeUs(path string) bool {
	switch strings.ToLower(strings.TrimPrefix(fileExt(path), ".")) {
	case "mp3", "flac", "ogg", "oga", "opus", "m4a", "m4b", "mp4", "aif", "aiff", "aifc":
		return true
	}
	return false
}

// jsTrimSpace:同 JS 的 String.prototype.trim:去掉首尾的空白(Zs 类、制表符、换页、垂直制表、BOM)和行终止符;U+0085 不算。
func jsTrimSpace(s string) string {
	return strings.TrimFunc(s, func(r rune) bool {
		switch r {
		case '\t', '\n', '\v', '\f', '\r', 0xFEFF, 0x2028, 0x2029:
			return true
		}
		return unicode.Is(unicode.Zs, r)
	})
}

// nodeBaseName:同 Node 的 basename(p, extname(p)):最后一段去掉最后一个「.」起的扩展名;「.」在开头(隐藏文件)不算扩展名。
func nodeBaseName(path string) string {
	base := filepath.Base(path)
	if i := strings.LastIndex(base, "."); i > 0 {
		return base[:i]
	}
	return base
}

// anyListenLikelyGarbage:同它的 isLikelyGarbage(common/utils.ts,默认参数):按 UTF-16 码元数算比例,替换符、控制符(制表、换行、
// 回车除外)多于两成,可打印的不到八成,扩展拉丁(U+00A0~U+00FF)多于三成而 ASCII 字母不到两成,或扩展拉丁连着三个以上,算乱码。
// 一个字符按它第一个 UTF-16 码元判(增补平面的字符是高代理,算可打印)。夹具 testdata/anylisten/likely-garbage.json 是拿它的实现跑出来的。
func anyListenLikelyGarbage(s string) bool {
	if s == "" {
		return false
	}
	var units, bad, printable, extended, letters, run, longest int
	for _, r := range s {
		code := int(r)
		if r > 0xFFFF {
			code = 0xD800 + (int(r)-0x10000)>>10
			units += 2
		} else {
			units++
		}
		if r == utf8.RuneError {
			bad++
		}
		if code < 32 && code != 9 && code != 10 && code != 13 {
			bad++
		}
		if (code >= 32 && code <= 126) || (code >= 160 && code <= 0xFFFF) {
			printable++
		}
		if code >= 0xA0 && code <= 0xFF {
			extended++
			run++
			longest = max(longest, run)
		} else {
			run = 0
		}
		if (code >= 'A' && code <= 'Z') || (code >= 'a' && code <= 'z') {
			letters++
		}
	}
	n := float64(units)
	suspicious := float64(extended)/n > 0.3 && float64(letters)/n < 0.2
	return float64(bad)/n > 0.2 || float64(printable)/n < 0.8 || suspicious || longest >= 3
}

// anyListenTagArtist:标签里的歌手按 App 的规则还原、收重复值。编码 0 的那一栏按 Latin-1 原样(artistLatin1)还原,
// 别的编码读出来的字段本身也可能是错解过一次的乱码(UTF-16 / UTF-8 帧里写着 ÖÜ½ÜÂ×),同样还原。
func anyListenTagArtist(t localFileTags) string {
	raw := t.artist
	if t.artistLatin1 != "" {
		raw = t.artistLatin1
	}
	return strings.TrimSpace(collapseRepeatedTagArtist(strings.TrimSpace(repairLatin1CJK(raw))))
}

// collapseRepeatedTagArtist:按「;」拆开、各份去掉首尾空白(空的不算)、各自还原乱码后全都一样、至少两份,而且里面既有还原前是乱码的
// 一份、也有本来就是正常文字的一份时收成一份;别的原样。同 RepeatedTagValues.collapsing 的歌手那一栏。
func collapseRepeatedTagArtist(field string) string {
	if !strings.Contains(field, ";") {
		return field
	}
	value, count, garbled, plain := "", 0, false, false
	for _, piece := range strings.Split(field, ";") {
		raw := strings.Trim(piece, " \t")
		if raw == "" {
			continue
		}
		fixed := repairLatin1CJK(raw)
		if count > 0 && fixed != value {
			return field
		}
		value = fixed
		count++
		if fixed == raw {
			plain = true
		} else {
			garbled = true
		}
	}
	if count >= 2 && garbled && plain {
		return value
	}
	return field
}

// repairLatin1CJK:按 Latin-1 读出来的 GBK / Big5 字节还原成中文或日文,判据同 App 的 repairingCJKMojibake(单栏):有 U+00FF 以上
// 字符的不是这种乱码;带重音的西文(latin1ReadsAsText)不动;GBK、Big5 各按双字节成对解,解出来只能是汉字、常见符号、假名(假名只认
// GBK);两种都解得开时比常用字区的加权比例,一样多算 GBK。都不成立原样返回。
func repairLatin1CJK(s string) string {
	b := make([]byte, 0, len(s))
	high := false
	for _, r := range s {
		if r > 0xFF {
			return s
		}
		b = append(b, byte(r))
		high = high || r >= 0x80
	}
	if !high || latin1ReadsAsText(b) {
		return s
	}
	gbk, gbkCommon, gbkOK := decodeCJKPairs(b, true)
	big5, big5Common, big5OK := decodeCJKPairs(b, false)
	switch {
	case gbkOK && (!big5OK || gbkCommon >= big5Common):
		return gbk
	case big5OK:
		return big5
	}
	return s
}

// latin1ReadsAsText:同 PlayerTitleSplit.readsAsLatinText。高位字节全是带重音的字母(0xC0~0xFF,× ÷ 除外),而且至少有一个词
// 同时有 ASCII 字母和带重音的字母。
func latin1ReadsAsText(b []byte) bool {
	asciiLetter := func(c byte) bool { return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') }
	accented := func(c byte) bool { return c >= 0xC0 && c != 0xD7 && c != 0xF7 }
	for _, c := range b {
		if c >= 0x80 && !accented(c) {
			return false
		}
	}
	hasASCII, hasAccented := false, false
	for _, c := range append(append([]byte{}, b...), ' ') {
		if asciiLetter(c) {
			hasASCII = true
			continue
		}
		if accented(c) {
			hasAccented = true
			continue
		}
		if hasASCII && hasAccented {
			return true
		}
		hasASCII, hasAccented = false, false
	}
	return false
}

// decodeCJKPairs:同 App 的 decodedFields(单栏)。每个高位字节都得跟下一个配成那种编码的双字节字;common 是常用字区的加权比例。
// 转码走系统 iconv(gb18030ToUTF8 / big5ToUTF8,引擎不引第三方模块),只在补歌手、标签带高位字节时走到,结论按文件记下。
func decodeCJKPairs(b []byte, gbk bool) (string, float64, bool) {
	type pair struct{ lead, trail byte }
	var pairs []pair
	for i := 0; i < len(b); {
		if b[i] < 0x80 {
			i++
			continue
		}
		if i+1 >= len(b) || !cjkFormsPair(gbk, b[i], b[i+1]) {
			return "", 0, false
		}
		pairs = append(pairs, pair{b[i], b[i+1]})
		i += 2
	}
	convert := big5ToUTF8
	if gbk {
		convert = gb18030ToUTF8
	}
	out, err := convert(b)
	if err != nil || !utf8.Valid(out) {
		return "", 0, false
	}
	text := string(out)
	var wide []rune
	for _, r := range text {
		if r >= 0x80 {
			wide = append(wide, r)
		}
	}
	if len(wide) != len(pairs) || len(pairs) == 0 {
		return "", 0, false
	}
	common, ideographs, kanaRun := 0.0, 0, false
	for k, r := range wide {
		if !cjkIdeograph(r) && !cjkSymbol(r) && !(gbk && cjkKana(r)) {
			return "", 0, false
		}
		run := cjkKana(r) && ((k > 0 && cjkKana(wide[k-1])) || (k+1 < len(wide) && cjkKana(wide[k+1])))
		kanaRun = kanaRun || run
		common += cjkCommonWeight(gbk, pairs[k].lead, pairs[k].trail, r, run)
		if cjkIdeograph(r) {
			ideographs++
		}
	}
	if ideographs < 1 && !(gbk && kanaRun) {
		return "", 0, false
	}
	return text, common / float64(len(pairs)), true
}

func cjkFormsPair(gbk bool, lead, trail byte) bool {
	if gbk {
		return lead >= 0x81 && lead <= 0xFE && trail >= 0x40 && trail <= 0xFE && trail != 0x7F
	}
	return lead >= 0xA1 && lead <= 0xF9 && ((trail >= 0x40 && trail <= 0x7E) || (trail >= 0xA1 && trail <= 0xFE))
}

// cjkCommonWeight:同 PlayerTitleSplit.commonWeight。
func cjkCommonWeight(gbk bool, lead, trail byte, r rune, inKanaRun bool) float64 {
	if !gbk {
		if lead >= 0xA1 && lead <= 0xC6 {
			return 1
		}
		return 0
	}
	if cjkKana(r) {
		if inKanaRun {
			return 1
		}
		return 0.5
	}
	if lead >= 0xA1 && lead <= 0xA3 {
		return 1
	}
	if lead >= 0xB0 && lead <= 0xD7 && trail >= 0xA1 {
		return 1
	}
	return 0
}

func cjkKana(r rune) bool { return r >= 0x3040 && r <= 0x30FF }

func cjkIdeograph(r rune) bool {
	return (r >= 0x4E00 && r <= 0x9FFF) || (r >= 0x3400 && r <= 0x4DBF) || (r >= 0xF900 && r <= 0xFAFF)
}

func cjkSymbol(r rune) bool {
	switch {
	case r >= 0x3000 && r <= 0x303F, r >= 0xFF00 && r <= 0xFFEF, r >= 0x2010 && r <= 0x203B,
		r == 0xB0, r == 0xB1, r == 0xB7, r == 0xD7, r == 0xF7,
		r >= 0x2160 && r <= 0x217F, r >= 0x2190 && r <= 0x2199, r >= 0x2460 && r <= 0x24FF, r >= 0x25A0 && r <= 0x26FF:
		return true
	}
	return false
}
