package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const (
	singleFileAlbumMinDurationSecs = 15 * 60
	singleFileAlbumBoundaryEpsilon = 0.001
	singleFileAlbumSearchTimeout   = lyricSearchDeadline + 5*time.Second
)

// singleFileAlbumIdentity 描述播放器里那个「文件」，不包含会随专辑内曲目变化的歌名和专辑名。
// 单文件精选集播放时播放器会把标签从一首歌切到下一首，但文件总时长、歌手和播放器不会变。
type singleFileAlbumIdentity struct {
	Bundle   string
	Artist   string
	Duration float64
}

func singleFileAlbumIdentityOf(s snapshot) (singleFileAlbumIdentity, bool) {
	if s.Radio || s.Stream || s.Spoken || s.SodaPreviewPending || s.NotAudio || s.Remote ||
		s.Duration < singleFileAlbumMinDurationSecs {
		return singleFileAlbumIdentity{}, false
	}
	return singleFileAlbumIdentity{
		Bundle:   s.Bundle,
		Artist:   normLoose(s.Artist),
		Duration: s.Duration,
	}, true
}

func singleFileAlbumDurationTolerance(duration float64) float64 {
	return math.Max(2, duration*0.0025)
}

func (a singleFileAlbumIdentity) same(b singleFileAlbumIdentity) bool {
	if a.Bundle != b.Bundle || a.Artist != b.Artist {
		return false
	}
	return math.Abs(a.Duration-b.Duration) <= singleFileAlbumDurationTolerance(math.Max(a.Duration, b.Duration))
}

type singleFileAlbumTrack struct {
	Index        int     `json:"index"`
	Title        string  `json:"title"`
	DurationSecs float64 `json:"duration_secs"`
}

type singleFileAlbumPlan struct {
	IsAlbum           bool
	Artist            string
	Album             string
	Disc              int
	Tracks            []singleFileAlbumTrack
	TotalDurationSecs float64
	Confidence        float64
	Source            string
}

type singleFileAlbumPromptInput struct {
	Artist   string  `json:"artist"`
	Title    string  `json:"current_title"`
	Album    string  `json:"album_hint"`
	Duration float64 `json:"file_duration_secs"`
	Position float64 `json:"position_secs"`
}

var singleFileAlbumSystemPrompt = `You identify long single-file album or compilation recordings.
The input is a JSON object describing one long audio file currently being played by a desktop music player.
The player may show the first song's title instead of the compilation's title, and its album field may be unknown.

Decide whether this long file is a complete album or compilation whose tracks are concatenated in order.
Use the artist, current title, album hint, total file duration, and current playback position.
Return every track in playback order, with its individual duration in seconds.
The sum of all track durations must be very close to file_duration_secs.
For a multi-disc release, "disc" is the numeric disc number and "album" should name this disc's album or compilation.
If the evidence is insufficient or the file is not a track-by-track album/compilation, return is_album=false and an empty tracks array.
Never invent tracks when the identification is uncertain.

Reply with JSON only, using exactly this schema and no Markdown:
{
  "is_album": true,
  "artist": "artist name",
  "album": "album or compilation name",
  "disc": 1,
  "tracks": [
    {"index": 1, "title": "song title", "duration_secs": 240.2}
  ],
  "total_duration_secs": 3047.0,
  "confidence": 0.95
}
`

func singleFileAlbumUserPrompt(in singleFileAlbumPromptInput) (string, error) {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(in); err != nil {
		return "", fmt.Errorf("encode single-file album input: %w", err)
	}
	return strings.TrimSpace(b.String()), nil
}

func singleFileAlbumInputFor(s snapshot, now time.Time) singleFileAlbumPromptInput {
	position := s.Position
	if s.Playing && !s.AnchorTS.IsZero() && s.Rate > 0 {
		position += now.Sub(s.AnchorTS).Seconds() * s.Rate
	}
	if position < 0 {
		position = 0
	}
	if position > s.Duration {
		position = s.Duration
	}
	return singleFileAlbumPromptInput{
		Artist:   s.Artist,
		Title:    s.Title,
		Album:    s.Album,
		Duration: s.Duration,
		Position: position,
	}
}

func recognizeSingleFileAlbum(ctx context.Context, hc *http.Client, a userKeyAccount, in singleFileAlbumPromptInput) (singleFileAlbumPlan, bool, error) {
	if plan, ok := recognizeSingleFileAlbumFromCatalog(ctx, in); ok {
		return plan, true, nil
	}

	user, err := singleFileAlbumUserPrompt(in)
	if err != nil {
		return singleFileAlbumPlan{}, false, err
	}
	body, err := llmPostChat(ctx, hc, a.endpoint, a, singleFileAlbumSystemPrompt, user)
	if err != nil {
		return singleFileAlbumPlan{}, false, err
	}
	text, ok := llmReplyText(body)
	if !ok {
		return singleFileAlbumPlan{}, false, errors.New("single-file album: unexpected chat reply")
	}
	plan, err := parseSingleFileAlbumAnswer(text, in.Duration)
	if err != nil {
		return singleFileAlbumPlan{}, false, err
	}
	if plan.IsAlbum && !verifySingleFileAlbumModelPlan(in, plan) {
		return singleFileAlbumPlan{}, false, errors.New("single-file album: model plan did not pass evidence checks")
	}
	if plan.IsAlbum {
		plan.Source = "llm"
	}
	return plan, plan.IsAlbum, nil
}

func llmReplyText(body []byte) (string, bool) {
	var reply llmReply
	if json.Unmarshal(body, &reply) != nil || len(reply.Choices) == 0 {
		return "", false
	}
	choice := reply.Choices[0]
	if choice.Message.Refusal != "" || choice.FinishReason == "content_filter" {
		return "", false
	}
	text, ok := llmContentText(choice.Message.Content)
	if !ok {
		return "", false
	}
	return llmAnswerText(text), true
}

type singleFileAlbumRaw struct {
	IsAlbum *bool                     `json:"is_album"`
	Artist  *string                   `json:"artist"`
	Album   *string                   `json:"album"`
	Disc    *singleFileAlbumDisc      `json:"disc"`
	Tracks  *[]singleFileAlbumRawSong `json:"tracks"`
	Total   *float64                  `json:"total_duration_secs"`
	Conf    *float64                  `json:"confidence"`
}

type singleFileAlbumRawSong struct {
	Index    *int     `json:"index"`
	Title    *string  `json:"title"`
	Duration *float64 `json:"duration_secs"`
}

type singleFileAlbumDisc int

func (d *singleFileAlbumDisc) UnmarshalJSON(raw []byte) error {
	var number json.Number
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	if err := dec.Decode(&number); err == nil {
		n, err := strconv.Atoi(number.String())
		if err != nil || n <= 0 {
			return errors.New("disc must be a positive integer")
		}
		*d = singleFileAlbumDisc(n)
		return nil
	}
	var s string
	if err := json.Unmarshal(raw, &s); err != nil {
		return errors.New("disc must be a number or disc label")
	}
	n, ok := normalizeSingleFileAlbumDisc(s)
	if !ok {
		return fmt.Errorf("invalid disc label %q", s)
	}
	*d = singleFileAlbumDisc(n)
	return nil
}

var singleFileAlbumDiscRe = regexp.MustCompile(`(?i)^(?:(?:cd|disc|disk)[\s._-]*|第[\s._-]*)?(?:碟[\s._-]*)?(\d+)(?:[\s._-]*(?:碟|张))?$`)

func normalizeSingleFileAlbumDisc(s string) (int, bool) {
	s = strings.TrimSpace(strings.ReplaceAll(s, "：", ":"))
	m := singleFileAlbumDiscRe.FindStringSubmatch(s)
	if len(m) != 2 {
		return 0, false
	}
	n, err := strconv.Atoi(m[1])
	if err != nil || n <= 0 {
		return 0, false
	}
	return n, true
}

func singleFileAlbumJSONBlock(answer string) (string, error) {
	s := strings.TrimSpace(llmAnswerText(answer))
	if s == "" {
		return "", errors.New("empty answer")
	}
	if !strings.HasPrefix(s, "```") {
		if strings.Contains(s, "```") {
			return "", errors.New("incomplete or extra code fence")
		}
		return s, nil
	}
	if !strings.HasSuffix(s, "```") || strings.Count(s, "```") != 2 {
		return "", errors.New("incomplete or extra code fence")
	}
	inner := strings.TrimSuffix(strings.TrimPrefix(s, "```"), "```")
	line, body, ok := strings.Cut(inner, "\n")
	if !ok || strings.TrimSpace(strings.TrimSuffix(line, "\r")) != "json" {
		return "", errors.New("code fence must be exactly ```json")
	}
	body = strings.TrimSpace(body)
	if body == "" {
		return "", errors.New("empty JSON block")
	}
	return body, nil
}

func decodeSingleFileAlbumJSON(text string, dst any) error {
	dec := json.NewDecoder(strings.NewReader(text))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		return err
	}
	var extra any
	if err := dec.Decode(&extra); err != io.EOF {
		if err == nil {
			return errors.New("more than one JSON value")
		}
		return err
	}
	return nil
}

func parseSingleFileAlbumAnswer(answer string, localDuration float64) (singleFileAlbumPlan, error) {
	rawJSON, err := singleFileAlbumJSONBlock(answer)
	if err != nil {
		return singleFileAlbumPlan{}, err
	}
	var raw singleFileAlbumRaw
	if err := decodeSingleFileAlbumJSON(rawJSON, &raw); err != nil {
		return singleFileAlbumPlan{}, fmt.Errorf("single-file album JSON: %w", err)
	}
	if raw.IsAlbum == nil {
		return singleFileAlbumPlan{}, errors.New("single-file album JSON: missing is_album")
	}
	if raw.Tracks == nil {
		return singleFileAlbumPlan{}, errors.New("single-file album JSON: missing tracks")
	}
	if !*raw.IsAlbum {
		if len(*raw.Tracks) != 0 {
			return singleFileAlbumPlan{}, errors.New("single-file album JSON: is_album=false requires empty tracks")
		}
		return singleFileAlbumPlan{IsAlbum: false}, nil
	}
	if localDuration <= 0 {
		return singleFileAlbumPlan{}, errors.New("single-file album JSON: local duration must be positive")
	}
	if raw.Artist == nil || strings.TrimSpace(*raw.Artist) == "" {
		return singleFileAlbumPlan{}, errors.New("single-file album JSON: missing artist")
	}
	if raw.Album == nil || strings.TrimSpace(*raw.Album) == "" {
		return singleFileAlbumPlan{}, errors.New("single-file album JSON: missing album")
	}
	if raw.Disc == nil {
		return singleFileAlbumPlan{}, errors.New("single-file album JSON: missing disc")
	}
	if raw.Total == nil {
		return singleFileAlbumPlan{}, errors.New("single-file album JSON: missing total_duration_secs")
	}
	if raw.Conf == nil {
		return singleFileAlbumPlan{}, errors.New("single-file album JSON: missing confidence")
	}
	if math.IsNaN(*raw.Total) || math.IsInf(*raw.Total, 0) || *raw.Total <= 0 {
		return singleFileAlbumPlan{}, errors.New("single-file album JSON: invalid total_duration_secs")
	}
	if math.IsNaN(*raw.Conf) || math.IsInf(*raw.Conf, 0) || *raw.Conf < 0 || *raw.Conf > 1 {
		return singleFileAlbumPlan{}, errors.New("single-file album JSON: confidence must be between 0 and 1")
	}
	if len(*raw.Tracks) < 2 {
		return singleFileAlbumPlan{}, errors.New("single-file album JSON: fewer than two tracks")
	}
	tracks := make([]singleFileAlbumTrack, 0, len(*raw.Tracks))
	sum := 0.0
	lastIndex := 0
	for i, tr := range *raw.Tracks {
		if tr.Index == nil || tr.Title == nil || tr.Duration == nil {
			return singleFileAlbumPlan{}, fmt.Errorf("single-file album JSON: track %d is missing a field", i+1)
		}
		if *tr.Index <= lastIndex {
			return singleFileAlbumPlan{}, fmt.Errorf("single-file album JSON: track %d index is not increasing", i+1)
		}
		title := strings.TrimSpace(*tr.Title)
		if title == "" {
			return singleFileAlbumPlan{}, fmt.Errorf("single-file album JSON: track %d title is empty", i+1)
		}
		if math.IsNaN(*tr.Duration) || math.IsInf(*tr.Duration, 0) || *tr.Duration <= 0 {
			return singleFileAlbumPlan{}, fmt.Errorf("single-file album JSON: track %d duration is invalid", i+1)
		}
		lastIndex = *tr.Index
		sum += *tr.Duration
		tracks = append(tracks, singleFileAlbumTrack{Index: *tr.Index, Title: title, DurationSecs: *tr.Duration})
	}
	tolerance := singleFileAlbumDurationTolerance(localDuration)
	if math.Abs(sum-*raw.Total) > tolerance {
		return singleFileAlbumPlan{}, fmt.Errorf("single-file album JSON: track sum %.3f does not match total %.3f", sum, *raw.Total)
	}
	if math.Abs(sum-localDuration) > tolerance {
		return singleFileAlbumPlan{}, fmt.Errorf("single-file album JSON: track sum %.3f does not match file duration %.3f", sum, localDuration)
	}
	return singleFileAlbumPlan{
		IsAlbum:           true,
		Artist:            strings.TrimSpace(*raw.Artist),
		Album:             strings.TrimSpace(*raw.Album),
		Disc:              int(*raw.Disc),
		Tracks:            tracks,
		TotalDurationSecs: sum,
		Confidence:        *raw.Conf,
		Source:            "llm",
	}, nil
}

// singleFileAlbumTrackAt 返回播放位置对应的曲目下标与该曲目在长音频里的起点（秒）。
// 恰好落在边界上时进入下一首，末尾及略微越界的位置归最后一首。
func singleFileAlbumTrackAt(plan singleFileAlbumPlan, positionSecs float64) (index int, artist string, title string, startSecs, durationSecs float64, ok bool) {
	if len(plan.Tracks) == 0 {
		return 0, "", "", 0, 0, false
	}
	if positionSecs < 0 {
		positionSecs = 0
	}
	start := 0.0
	for i, track := range plan.Tracks {
		end := start + track.DurationSecs
		if i == len(plan.Tracks)-1 || positionSecs < end {
			return i, plan.Artist, track.Title, start, track.DurationSecs, true
		}
		start = end
	}
	return len(plan.Tracks) - 1, plan.Artist,
		plan.Tracks[len(plan.Tracks)-1].Title, plan.TotalDurationSecs - plan.Tracks[len(plan.Tracks)-1].DurationSecs,
		plan.Tracks[len(plan.Tracks)-1].DurationSecs, true
}

var (
	singleFileAlbumLRCStamp  = regexp.MustCompile(`^\[(\d{1,5}):(\d{2})(?:\.(\d{1,3}))?\]`)
	singleFileAlbumYRCHeader = regexp.MustCompile(`^\[(\d+),(\d+)\]`)
	singleFileAlbumYRCWord   = regexp.MustCompile(`\((\d+),(\d+)(?:,([^()]*))?\)`)
)

func shiftSingleFileAlbumLRC(lrc string, offsetSecs float64) string {
	if lrc == "" || offsetSecs == 0 {
		return lrc
	}
	offsetMs := int64(math.Floor(offsetSecs * 1000))
	lines := strings.Split(lrc, "\n")
	for i, line := range lines {
		lines[i] = shiftLRCStampsInLine(line, offsetMs)
	}
	return strings.Join(lines, "\n")
}

func shiftLRCStampsInLine(line string, offsetMs int64) string {
	var b strings.Builder
	rest := line
	for {
		m := singleFileAlbumLRCStamp.FindStringSubmatchIndex(rest)
		if m == nil {
			b.WriteString(rest)
			break
		}
		if m[0] > 0 {
			b.WriteString(rest[:m[0]])
		}
		minutes, _ := strconv.ParseInt(rest[m[2]:m[3]], 10, 64)
		seconds, _ := strconv.ParseInt(rest[m[4]:m[5]], 10, 64)
		fracDigits := 0
		fracMs := int64(0)
		if m[6] >= 0 {
			fracText := rest[m[6]:m[7]]
			fracDigits = len(fracText)
			frac, _ := strconv.ParseInt(fracText, 10, 64)
			switch fracDigits {
			case 1:
				fracMs = frac * 100
			case 2:
				fracMs = frac * 10
			default:
				fracMs = frac
			}
		}
		ms := (minutes*60+seconds)*1000 + fracMs + offsetMs
		if ms < 0 {
			ms = 0
		}
		unit := int64(1)
		switch fracDigits {
		case 1:
			unit = 100
		case 2:
			unit = 10
		}
		// 偏移只能向下取到原时间戳的精度,不能四舍五入向上越过当前子曲目时长边界。
		ms = ms / unit * unit
		newMin, newSec := ms/60000, (ms%60000)/1000
		fmt.Fprintf(&b, "[%02d:%02d", newMin, newSec)
		if fracDigits > 0 {
			fmt.Fprintf(&b, ".%0*d", fracDigits, (ms%1000)/unit)
		}
		b.WriteByte(']')
		rest = rest[m[1]:]
	}
	return b.String()
}

func shiftSingleFileAlbumYRC(yrc string, offsetSecs float64) string {
	if yrc == "" || offsetSecs == 0 {
		return yrc
	}
	offsetMs := int64(math.Floor(offsetSecs * 1000))
	lines := strings.Split(yrc, "\n")
	for i, line := range lines {
		if m := singleFileAlbumYRCHeader.FindStringSubmatchIndex(line); m != nil {
			startMs := shiftedMilliseconds(line[m[2]:m[3]], offsetMs)
			line = "[" + strconv.FormatInt(startMs, 10) + "," + line[m[4]:m[5]] + "]" + line[m[1]:]
		}
		line = singleFileAlbumYRCWord.ReplaceAllStringFunc(line, func(word string) string {
			wm := singleFileAlbumYRCWord.FindStringSubmatch(word)
			if len(wm) == 0 {
				return word
			}
			start := shiftedMilliseconds(wm[1], offsetMs)
			if wm[3] != "" || strings.Count(word, ",") >= 2 {
				return "(" + strconv.FormatInt(start, 10) + "," + wm[2] + "," + wm[3] + ")"
			}
			return "(" + strconv.FormatInt(start, 10) + "," + wm[2] + ")"
		})
		lines[i] = line
	}
	return strings.Join(lines, "\n")
}

func shiftedMilliseconds(text string, offsetMs int64) int64 {
	start, _ := strconv.ParseInt(text, 10, 64)
	start += offsetMs
	if start < 0 {
		return 0
	}
	return start
}

func offsetSingleFileAlbumEntryLyrics(e enrichEntry, offsetSecs float64) enrichEntry {
	e.Lyrics = bt(shiftSingleFileAlbumLRC(e.Lyrics.String(), offsetSecs))
	e.LyricsTr = bt(shiftSingleFileAlbumLRC(e.LyricsTr.String(), offsetSecs))
	e.LyricsRoma = bt(shiftSingleFileAlbumLRC(e.LyricsRoma.String(), offsetSecs))
	e.LyricsYRC = bt(shiftSingleFileAlbumYRC(e.LyricsYRC.String(), offsetSecs))
	e.LyricsBG = bt(shiftSingleFileAlbumYRC(e.LyricsBG.String(), offsetSecs))
	return e
}

func singleFileAlbumEmptyEntry(durationSecs float64) enrichEntry {
	return enrichEntry{DurationSecs: durationSecs, ResolvedDurationSecs: durationSecs}
}

func singleFileAlbumEntryWithDisplayMetadata(e enrichEntry, plan singleFileAlbumPlan, index int) enrichEntry {
	if index < 0 || index >= len(plan.Tracks) {
		return e
	}
	e.DisplayTitle = strings.TrimSpace(plan.Tracks[index].Title)
	e.DisplayArtist = strings.TrimSpace(plan.Artist)
	e.DisplayAlbum = strings.TrimSpace(plan.Album)
	return e
}

func searchSingleFileAlbumLyrics(ctx context.Context, parentKey string, plan singleFileAlbumPlan, index int, durationSecs float64) enrichEntry {
	if index < 0 || index >= len(plan.Tracks) {
		return enrichEntry{}
	}
	startSecs := 0.0
	for i := 0; i < index; i++ {
		startSecs += plan.Tracks[i].DurationSecs
	}
	track := plan.Tracks[index]
	roundCtx, round := withLyricSourceRound(ctx)
	roundCtx, queries := withLyricQueryLog(roundCtx)
	ne, scored := scoredLyricCandidates(roundCtx, plan.Artist, track.Title, plan.Album, track.DurationSecs)
	e, picked := lyricsEntryFromScored(
		lyricsDecisionPathSingleFileAlbum,
		plan.Artist, track.Title, plan.Album, track.DurationSecs,
		ne, scored, round.skippedSources(), queries.queries(), false, "", nil,
	)
	if e.LyricsDecision != nil {
		e.LyricsDecision.statsAsked = round.askedSources()
		e.LyricsDecision.statsSkips = round.statsSkips()
		e.LyricsDecision.skipStats = roundCtx.Err() != nil || lyricSourceStatsOff(roundCtx)
	}
	e.LyricsListedAlbum = plan.Album
	e.LyricsSourcesEnabled = round.enabledSources()
	traceLyricsDecision(parentKey, e.LyricsDecision)
	if picked == nil {
		e = singleFileAlbumEmptyEntry(track.DurationSecs)
		e.LyricsDecision = nil
		e.LyricsDecisionApplied = nil
		e = singleFileAlbumEntryWithDisplayMetadata(e, plan, index)
		return e
	}
	e.DurationSecs = track.DurationSecs
	e.ResolvedDurationSecs = track.DurationSecs
	e = offsetSingleFileAlbumEntryLyrics(e, startSecs)
	e = singleFileAlbumEntryWithDisplayMetadata(e, plan, index)
	log.Printf("single-file album: %s - %s starts at %.3fs, lyrics source %s", plan.Artist, track.Title, startSecs, e.LyricsSource)
	return e
}

func shiftLRCTimestampsForSingleFileAlbum(lrc string, offsetSecs float64) string {
	return shiftSingleFileAlbumLRC(lrc, offsetSecs)
}
