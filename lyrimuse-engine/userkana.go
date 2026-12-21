package main

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
)

// 用户手改的读音(10 章决策 119)。
//
// 罗马音:歌词管理保存时罗马音的行文字改了(或者原来就是用户写的、这次只跟着挪了时间戳),记下这份读音的指纹
// (LyricsRomaUser)。App 比对指纹认出用户写的读音:照原样显示,不套屏上那几道修正;日文逐字行按它标逐词读音。
// 导出照原样(pinExportRoma)。歌词文件夹里手改的 .roma.lrc 读进来时同样记。
//
// 假名标注:歌词管理改振假名时 App 交整份(LyricsKanaUser,格式同 lyrics_kana:一行 `[kana:]` 加改过的那些行)。
// 正文换了时只留文字还一样的行,一行也留(用户逐行改的,不像借来的那样要防偶然对上)。

// romaUserDigest:读音全文的 SHA-256 前 8 字节,十六进制。App 的 EnrichCacheReader.romaUserDigest 是它的镜像。
func romaUserDigest(roma string) string {
	sum := sha256.Sum256([]byte(roma))
	return hex.EncodeToString(sum[:8])
}

// romaIsUserWritten:条目现在的读音是不是用户写的那一份。
func romaIsUserWritten(e enrichEntry) bool {
	return e.LyricsRomaUser != "" && !e.LyricsRoma.IsZero() && e.LyricsRomaUser == romaUserDigest(e.LyricsRoma.String())
}

// userWroteRoma:这次保存后的读音算不算用户写的。只认手改保存(MarkManual 且不是采纳候选):行文字跟原来不同,
// 或者原来就是用户写的、这次行文字没变(只挪了时间戳)。
func userWroteRoma(req enrichEditRequest, oldRoma, newRoma string, oldUser bool) bool {
	if !req.MarkManual || req.FromManualPick || strings.TrimSpace(newRoma) == "" {
		return false
	}
	return oldUser || !sameLRCLineTexts(oldRoma, newRoma)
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
