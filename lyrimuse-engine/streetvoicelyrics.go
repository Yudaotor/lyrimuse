package main

import (
	"context"
	"strings"
)

// 街声歌曲缓存库里的歌词(ZLYRICS,上传者给这首登的,歌曲页上显示的就是它),读法和认法见 streetvoicelocal.go。只读本机那份,
// 不问街声的接口。多数是不带时间的文字,少数是 LRC(库里另有 ZISLYRICSLRC 标着,这里按正文本身认,标错了也不会把文字当成带时间的)。
//
// 它**不是歌词源**(同洛雪、ytm-rs 本机歌词):不能按歌名搜,只有街声列出来过、放过的歌才有,不进源清单、没有开关。认的是歌名加
// 上传者昵称都对得上的那一首,跟是不是正在用街声放无关:补空扫描、重新匹配时也读得到。见 09 章决策 530。

// streetVoiceLocalLyricsSource:街声本机歌词那份候选的来源名。
const streetVoiceLocalLyricsSource = "streetvoice"

// streetVoiceLyricsText:库里那份歌词整理成能用的正文;timed 是带时间轴。没填、填的是占位(街声把没填的存成「undefined」)、
// 只有歌名或一张职员表时为空。
func streetVoiceLyricsText(raw, title string) (text string, timed bool) {
	text = strings.TrimSpace(strings.NewReplacer("\r\n", "\n", "\r", "\n").Replace(raw))
	switch {
	case text == "" || text == "undefined" || text == "null":
		return "", false
	case isTimedLRC(text):
		return text, true
	case plainTextWithoutLyrics(text, title) || lyricsAreCreditsOnly(text):
		return "", false
	}
	return text, false
}

// streetVoiceLocalLyricsFor 给歌词检索用。两边时长都知道、明显不是同一条录音(sourceDurationFits)时不用。
func streetVoiceLocalLyricsFor(artist, title string, durationSecs float64) (lyricSourceResult, bool) {
	s, ok := streetVoicePlayingSong(artist, title)
	if !ok || !sourceDurationFits(durationSecs, s.lengthSecs()) {
		return lyricSourceResult{}, false
	}
	text, timed := streetVoiceLyricsText(s.lyrics, s.Name)
	if text == "" {
		return lyricSourceResult{}, false
	}
	return lyricSourceResult{source: streetVoiceLocalLyricsSource, lyr: text, plainOnly: !timed, matchTitle: s.Name, matchArtist: s.Artist,
		srcDur: s.lengthSecs(), identityFromLocalClient: true}, true
}

// streetVoiceLocalProvider 把街声本机歌词接到统一接口上:按播放器原样标签在它的歌曲缓存里认这一首,认不出、没填歌词时交空结果。
type streetVoiceLocalProvider struct{ desc *ProviderDescriptor }

func (p streetVoiceLocalProvider) Descriptor() *ProviderDescriptor { return p.desc }

func (p streetVoiceLocalProvider) Resolve(ctx context.Context, q ProviderQuery, env RoundEnv) SourceResult {
	artist, title, _ := env.IdentityFields()
	r, _ := streetVoiceLocalLyricsFor(artist, title, q.DurationSecs)
	return r
}
