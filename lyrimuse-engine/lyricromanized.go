package main

import "strings"

// ---- 中日韩歌拿到的罗马字歌词 ----
//
// 韩国、越南曲库给中日韩歌录的歌词常是拼音、日文罗马音或韩文罗马字。共用语言闸 isProbablyWrongLanguageLyrics 只拦反方向
// (非中文歌配了中文词)。本地标签算不算中日韩歌由各源按自己的曲库判(Zing 连谚文也算,Genie 只认汉字、假名),歌词这一侧
// 共用 lyricsLookRomanized。见 09 章决策 483、485。

// vietnameseLetters:越南文才有的字母(ă đ ơ ư 和带下点、问号钩、波浪的元音)。拼音、日文罗马音、韩文罗马字里都没有。
const vietnameseLetters = "ăđơưạảấầẩẫậắằẳẵặẹẻẽếềểễệỉịọỏốồổỗộớờởỡợụủứừửữựỳỵỷỹ" +
	"ĂĐƠƯẠẢẤẦẨẪẬẮẰẲẴẶẸẺẼẾỀỂỄỆỈỊỌỎỐỒỔỖỘỚỜỞỠỢỤỦỨỪỬỮỰỲỴỶỸ"

// hasVietnameseLetters:s 里有没有越南文才有的字母。
func hasVietnameseLetters(s string) bool { return strings.ContainsAny(s, vietnameseLetters) }

// lyricsLookRomanized:歌词里一个汉字、假名、谚文都没有,也没有越南文才有的字母。本地标签是中日韩歌时,这样的歌词不是原文。
// 越南歌的标签常带中文艺名、中文括号,越南文歌词不算。
func lyricsLookRomanized(lyrics string) bool {
	return !containsCJKScript(lyrics) && !hasVietnameseLetters(lyrics)
}
