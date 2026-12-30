package main

// 纯文本兜底挑哪一份。没有带时间轴的词能用时收一份纯文本(PlainLyrics,歌词窗口给静态全文);同一首歌的另一场演出、另一个
// 剪辑,词常常不一样,所以有本录音自己的那份时先用它。见 09 章决策 443、528。

// recordingPlainText:某条录音的一份纯文本,带着它在源里登记的歌名、歌手、专辑、曲长。
type recordingPlainText struct {
	lyrics, title, artist, album string
	durationSecs                 float64
}

// plainTextQuery:在给哪一首挑纯文本。
type plainTextQuery struct {
	artist, title, album string
	durationSecs         float64
}

// recordingLengthMatches:源自报时长跟本地时长差在 lyricRecordingTriangleDurationTolerance 以内,两边都知道才算。
func recordingLengthMatches(sourceSecs, localSecs float64) bool {
	return durationsWithin(sourceSecs, localSecs, lyricRecordingTriangleDurationTolerance)
}

// plainTextCandidates:scored 里能当纯文本兜底的几份,按原来的先后:只有纯文本的候选(另一首歌的 anotherSong 不算),和候选带着的
// ownPlain。
func plainTextCandidates(scored []scoredLyricCandidateResult) []scoredLyricCandidateResult {
	var out []scoredLyricCandidateResult
	for _, c := range scored {
		if p := c.ownPlain; p.lyrics != "" {
			c = scoredLyricCandidateResult{Source: c.Source, Score: -1, PlainTextOnly: true, Lyrics: p.lyrics, Title: p.title, Artist: p.artist,
				Album: p.album, SourceReportedDurationSecs: p.durationSecs}
		}
		if c.PlainTextOnly && !c.anotherSong && c.Lyrics != "" && !plainTextWithoutLyrics(c.Lyrics, c.Title) {
			out = append(out, c)
		}
	}
	return out
}

// ofOtherRecording:这份纯文本挂在另一段录音上:自报时长对不上、版本限定词对不上,或者是名字不同的另一场演出、时长又没有
// 逐位吻合。
func (q plainTextQuery) ofOtherRecording(c scoredLyricCandidateResult) bool {
	return sourceReportsAnotherRecording(c.SourceReportedDurationSecs, q.durationSecs) ||
		versionTagsRejected(q.artist, q.title, q.album, q.durationSecs, c.Artist, c.Title, c.Album, c.SourceReportedDurationSecs) ||
		(liveAlbumIdentityConflict(q.artist, q.title, q.album, c.Title, c.Album) && !recordingLengthMatches(c.SourceReportedDurationSecs, q.durationSecs))
}

// ownRecordingPlainText:时长逐位吻合、版本也对得上的那份纯文本;选定了来源(sourceChoice)时只看那个源。没有时为空。
func ownRecordingPlainText(scored []scoredLyricCandidateResult, sourceChoice string, q plainTextQuery) (lyrics, source string) {
	var own []scoredLyricCandidateResult
	for _, c := range plainTextCandidates(scored) {
		if (sourceChoice == "" || c.Source == sourceChoice) && recordingLengthMatches(c.SourceReportedDurationSecs, q.durationSecs) && !q.ofOtherRecording(c) {
			own = append(own, c)
		}
	}
	return pickPlainText(own)
}

// plainTextFallbackFor:只有纯文本的候选里自动兜底采纳哪一份。调用方已经确认没有能当冠军的候选、没标纯音乐、条目还没有
// 纯文本。明摆着是另一段录音的(ofOtherRecording)排到最后,只在没有别的时用;其余按 pickPlainText。
func plainTextFallbackFor(scored []scoredLyricCandidateResult, q plainTextQuery) (lyrics, source string) {
	var same, other []scoredLyricCandidateResult
	for _, c := range plainTextCandidates(scored) {
		if q.ofOtherRecording(c) {
			other = append(other, c)
		} else {
			same = append(same, c)
		}
	}
	if lyrics, source = pickPlainText(same); lyrics != "" {
		return lyrics, source
	}
	return pickPlainText(other)
}

// pickPlainText 按原来的先后(打分环节排过)取第一份。各源排在哪一档是描述符的 PlainText:正在放的文件标签里自带的
// (localfile)、街声自己给这首歌登的词(plainTextFirst)排在最前;网易云 / QQ / 咪咕的(plainTextLast)排在别家后面,只在别家都
// 没有时才用(QQ 的正文常带「歌名 - 歌手」那一行标题)。
func pickPlainText(list []scoredLyricCandidateResult) (lyrics, source string) {
	for _, order := range []PlainTextOrder{plainTextFirst, plainTextNormal, plainTextLast} {
		for _, c := range list {
			if lyricSourcePlainTextOrder(c.Source) == order {
				return c.Lyrics, c.Source
			}
		}
	}
	return "", ""
}
