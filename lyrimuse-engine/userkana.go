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
