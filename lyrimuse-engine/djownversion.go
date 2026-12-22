package main

import (
	"maps"
	"regexp"
	"slices"
	"strings"
)

// DJ 自己发的歌,平台给歌名补上「(DJ版)」「(DJ Krix痕版)」,播放器报的歌名却没有:同一个 DJ、时长逐位吻合、只多出这一个
// 版名,是同一次录音的命名差异,版本闸不扣、不拦。别的歌手名下的 DJ 版是另一位 DJ 的改编,照旧当另一个版本。
// 打分层(scoreLyricCandidateDetailed)和检索层(versionTagsRejected)共用。见 09 章决策 529。

// djCreditRe:署名里的一个人是不是 DJ。「DJ」全大写时后面可以直接接名字(「DJKrix痕」「DJ阿君」);大小写混写的要隔一个
// 分隔符或接汉字,「Django」「Djavan」不算。
var djCreditRe = regexp.MustCompile(`^(?:DJ|[Dd][Jj](?:[\s._\-·]|\p{Han}))`)

// djCreditNames:署名里各位 DJ 去掉「DJ」之后的名字(normLoose)。只写着「DJ」、没有名字的不算。
func djCreditNames(artist string) []string {
	var out []string
	for _, p := range strings.FieldsFunc(foldFullwidthAlnum(artist), isArtistCreditMatchSep) {
		p = strings.TrimSpace(p)
		if !djCreditRe.MatchString(p) {
			continue
		}
		if name := strings.TrimPrefix(normLoose(stripParens(p)), "dj"); name != "" {
			out = append(out, name)
		}
	}
	return out
}

// djOwnVersionNaming:候选跟本地只差一个 DJ 版名,而本地署名和候选署名里有同一位 DJ,双方自报时长差在
// lyricRecordingTriangleDurationTolerance 以内。版名里写着名字的(「DJ小鱼儿版」)必须就是这位 DJ;除了 DJ 版名,别的版本限定词
// 两边要一样。
func djOwnVersionNaming(localArtist, localTitle, localAlbum string, localDurationSecs float64,
	candArtist, candTitle, candAlbum string, candDurationSecs float64) bool {
	if !durationsWithin(localDurationSecs, candDurationSecs, lyricRecordingTriangleDurationTolerance) {
		return false
	}
	local, cand := recordingVersionTags(localTitle, localAlbum), recordingVersionTags(candTitle, candAlbum)
	if !cand[djRemixVersionTag] || explicitnessConflict(localTitle, localAlbum, candTitle, candAlbum) {
		return false
	}
	// 本地也写着 DJ 版名时,候选删掉这一个之后两边必然不一样:两边都有版名的不归这里管。
	delete(cand, djRemixVersionTag)
	if !maps.Equal(local, cand) {
		return false
	}
	credited := djCreditNames(candArtist)
	shared := slices.DeleteFunc(djCreditNames(localArtist), func(n string) bool { return !slices.Contains(credited, n) })
	if len(shared) == 0 {
		return false
	}
	for _, seg := range append(titleQualifierSegments(candTitle), titleQualifierSegments(candAlbum)...) {
		for _, tag := range djRemixTagPattern.FindAllString(normLoose(seg), -1) {
			name := strings.TrimSuffix(strings.TrimPrefix(tag, "dj"), "版")
			if name != "" && !slices.Contains(shared, name) {
				return false
			}
		}
	}
	return true
}
