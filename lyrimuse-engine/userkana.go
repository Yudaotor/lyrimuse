package main

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
)

// 用户手改的读音(10 章决策 119)。
//
// 罗马音:按句记。歌词管理保存、歌词文件夹里手改的 .roma.lrc 读进来时,跟原来不一样的那几句各记一个指纹(LyricsRomaUser)。
// App 只把指纹对得上的句子当用户写的:照原样显示,不套屏上那几道修正,日文逐字行按它标逐词读音;没改的句子照旧。
// 别记成整首:歌词源的断词跟分词器不同,整首都当用户写的,没改的句子也会丢掉逐词读音。有手改的句子时导出照原样
// (pinExportRoma)。
//
// 假名标注:歌词管理改振假名时 App 交整份(LyricsKanaUser,格式同 lyrics_kana:一行 `[kana:]` 加改过的那些行)。
// 正文换了时只留文字还一样的行,一行也留(用户逐行改的,不像借来的那样要防偶然对上)。
//
// 两样都在用户重新自动匹配、采纳候选时清掉(回到自动的读音);机器自己的重算、清理不碰用户写的句子(userRomaHeld)。

// romaLineDigest:一句读音(去掉时间戳和首尾空白)的 SHA-256 前 4 字节,十六进制。App 的 UserReading.romaLineDigest 是它的镜像。
func romaLineDigest(text string) string {
	sum := sha256.Sum256([]byte(text))
	return hex.EncodeToString(sum[:4])
}

// userRomaLines:roma 里哪几句是用户写的,返回它们的指纹(空格隔开,按先后、不重复)。同一时间戳上原来就是这句文字的不算;
// 时间戳是新的(挪过、新加的),原来哪一句都不是这段文字才算。old 可以给几份(原样、导出的那份),跟哪份一样都算没改。
// oldUser 里已经记着、现在还在的句子照留。
func userRomaLines(roma, oldUser string, old ...string) string {
	kept := map[string]bool{}
	for _, d := range strings.Fields(oldUser) {
		kept[d] = true
	}
	byTag, texts := map[string]map[string]bool{}, map[string]bool{}
	for _, o := range old {
		for _, l := range parseLRCLines(o) {
			if byTag[l.tag] == nil {
				byTag[l.tag] = map[string]bool{}
			}
			byTag[l.tag][l.text], texts[l.text] = true, true
		}
	}
	var out []string
	seen := map[string]bool{}
	for _, l := range parseLRCLines(roma) {
		d := romaLineDigest(l.text)
		same := texts[l.text]
		if at := byTag[l.tag]; at != nil {
			same = at[l.text]
		}
		if (same && !kept[d]) || seen[d] {
			continue
		}
		seen[d] = true
		out = append(out, d)
	}
	return strings.Join(out, " ")
}

// hasUserRoma:现在这份罗马音里有用户写的句子(LyricsRomaUser 的指纹对得上)。别的路径换掉读音之后指纹对不上,就不算了。
func (e enrichEntry) hasUserRoma() bool {
	return e.LyricsRomaUser != "" && userRomaMatching(e.LyricsRoma.String(), e.LyricsRomaUser, nil) != ""
}

// userRomaHeld:罗马音归用户,机器不重算、不换掉:有用户写的句子,或者是在歌词文件夹里手改后照原样留着的(exportRomaPinned)。
func (e enrichEntry) userRomaHeld() bool {
	return e.LyricsRomaExportRules == exportRomaPinned || e.hasUserRoma()
}

// userRomaMatching:roma 里用户写的那几句(指纹在 user 里),keep 非 nil 时再按时间戳筛。时间戳照原样。
func userRomaMatching(roma, user string, keep func(tag string) bool) string {
	digests := map[string]bool{}
	for _, d := range strings.Fields(user) {
		digests[d] = true
	}
	var out []string
	for _, l := range parseLRCLines(roma) {
		if digests[romaLineDigest(l.text)] && (keep == nil || keep(l.tag)) {
			out = append(out, l.tag+l.text)
		}
	}
	return strings.Join(out, "\n")
}

// userRomaForNewLyrics:正文换了、罗马音没跟着换:只留用户写的、而且同一时间戳上正文还是那句的几句。别的句子描述的是旧正文,去掉。
func userRomaForNewLyrics(roma, user, oldLyrics, newLyrics string) string {
	if user == "" {
		return ""
	}
	before := map[string]string{}
	for _, l := range parseLRCLines(oldLyrics) {
		before[l.tag] += "\n" + l.text
	}
	after := map[string]string{}
	for _, l := range parseLRCLines(newLyrics) {
		after[l.tag] += "\n" + l.text
	}
	return userRomaMatching(roma, user, func(tag string) bool { return before[tag] != "" && before[tag] == after[tag] })
}

// refitUserKana:用户的假名标注对到新正文上,只留文字还一样的行。
func refitUserKana(kana, lyrics, yrc string) string {
	if kana == "" {
		return ""
	}
	byKey := kanaEntriesByLineKey(kana)
	if byKey == nil {
		return ""
	}
	var tag, body strings.Builder
	for _, t := range kanaTargetLines(lyrics, yrc) {
		raw, ok := byKey[kanaLineKey(t)]
		if !ok {
			continue
		}
		tag.WriteString(raw)
		body.WriteString("\n" + kanaTimePlaceholder + t)
	}
	if body.Len() == 0 {
		return ""
	}
	return "[kana:" + tag.String() + "]" + body.String()
}
