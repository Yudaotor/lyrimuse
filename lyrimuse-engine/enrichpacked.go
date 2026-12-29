package main

import (
	"bytes"
	"encoding/json"
	"iter"
	"maps"
	"slices"
)

// 主缓存在内存里的存法。enrichEntry 有一百多个字段、每条约 2KB,多数条目只用到其中三分之一;三万首的库光这些空位就
// 占几十 MB,每拷一次快照再占一份。enrichMap 里每条存成紧凑的 packedEntry,取出来时还原成 enrichEntry,
// 用的人看不出区别。见 15 章决策 221。
//
// 语义跟 map[string]enrichEntry 一样:赋值共用同一张表,零值可读不可写,并发读写照旧由调用方拿锁。

// enrichMap 歌词键 → 条目。
type enrichMap struct{ m map[string]*packedEntry }

func newEnrichMap(n int) enrichMap { return enrichMap{m: make(map[string]*packedEntry, n)} }

// enrichMapOf 把一份普通 map 装成 enrichMap。
func enrichMapOf(src map[string]enrichEntry) enrichMap {
	c := newEnrichMap(len(src))
	for k, e := range src {
		c.set(k, e)
	}
	return c
}

// at 取一条,没有就是零值。
func (c enrichMap) at(key string) enrichEntry {
	e, _ := c.get(key)
	return e
}

func (c enrichMap) get(key string) (enrichEntry, bool) {
	p, ok := c.m[key]
	if !ok {
		return enrichEntry{}, false
	}
	return p.unpack(), true
}

func (c enrichMap) has(key string) bool {
	_, ok := c.m[key]
	return ok
}

func (c enrichMap) set(key string, e enrichEntry) { c.m[key] = packEntry(&e) }

func (c enrichMap) del(key string) { delete(c.m, key) }

func (c enrichMap) size() int { return len(c.m) }

func (c enrichMap) isNil() bool { return c.m == nil }

// sortedKeys 全部键,按字典序。
func (c enrichMap) sortedKeys() []string { return slices.Sorted(maps.Keys(c.m)) }

func (c enrichMap) keys() iter.Seq[string] { return maps.Keys(c.m) }

// all 逐条过一遍。边走边改、边删的规矩跟 range map 一样。
func (c enrichMap) all() iter.Seq2[string, enrichEntry] {
	return func(yield func(string, enrichEntry) bool) {
		for k, p := range c.m {
			if !yield(k, p.unpack()) {
				return
			}
		}
	}
}

// clone 一份快照。只拷指针表:条目建好就不再改,两边之后各改各的。
func (c enrichMap) clone() enrichMap { return enrichMap{m: maps.Clone(c.m)} }

// MarshalJSON 键按字典序,跟 encoding/json 写 map 一样。
func (c enrichMap) MarshalJSON() ([]byte, error) {
	if c.m == nil {
		return []byte("null"), nil
	}
	var b bytes.Buffer
	b.WriteByte('{')
	for i, k := range c.sortedKeys() {
		if i > 0 {
			b.WriteByte(',')
		}
		kb, err := json.Marshal(k)
		if err != nil {
			return nil, err
		}
		b.Write(kb)
		b.WriteByte(':')
		eb, err := json.Marshal(c.at(k))
		if err != nil {
			return nil, err
		}
		b.Write(eb)
	}
	b.WriteByte('}')
	return b.Bytes(), nil
}

func (c *enrichMap) UnmarshalJSON(b []byte) error {
	var m map[string]enrichEntry
	if err := json.Unmarshal(b, &m); err != nil {
		return err
	}
	if m == nil {
		c.m = nil
		return nil
	}
	*c = enrichMapOf(m)
	return nil
}

// packedEntry 内存里的一条。字段跟 enrichEntry 同名同义;多数条目用不到的分成几组,整组为空就不占地方。
// 建好之后不再改:换内容就换一份新的,所以拷一份指针表就是一份快照。
type packedEntry struct {
	CoverURL               string
	AccentColor            string
	NeteaseURL             string
	AppleURL               string
	QQURL                  string
	QQAlbumMid             string
	QQSingerMid            string
	SpotifyURL             string
	Lyrics                 bodyText
	LyricsYRC              bodyText
	LyricsBGChecked        int
	LyricsSongwriters      []string
	SongLanguage           string
	CoverSource            string
	LyricsSource           string
	LyricsOrigin           string
	CoverAlbum             string
	LyricsScore            int
	LyricsSourcesSeen      []string
	LyricsSourcesResponded []string
	LyricsDecision         *lyricsDecision
	LyricsDecisionApplied  *lyricsDecision
	ResolvedDurationSecs   float64
	LyricsScoringVersion   int
	LyricsScoringRevision  int
	DurationSecs           float64
	TS                     int64
	ISRCs                  []string
	ISRCLevels             map[string]string
	ISRCLookup             string
	Song                   string
	BodyCRC                uint32
	MotionCoverChecked     bool
	BodyFields             uint8
	Instrumental           bool
	// 下面两个:这一格记的就是 CoverURL(「按哪张封面算的」,平时都是)。不一样时原样放在 rare 里。
	motionForCover, settledCover bool

	motion      *packedMotion
	rescore     *packedRescore
	reading     *packedReading
	retry       *packedRetry
	translation *packedTranslation
	players     *packedPlayers
	tracks      *packedTracks
	youtube     *packedYouTube
	cover       *packedCover
	asked       *packedAsked
	rare        *packedRare
}

// packedMotion 动态封面。
type packedMotion struct {
	MotionCoverURL              string
	MotionPreviewURL            string
	MotionCoverSources          string
	MotionCoverIdentityVerified bool
}

// packedRescore 重新评分的账。
type packedRescore struct {
	LyricsRescoreCount    int
	LyricsRescoreTS       int64
	LyricsRescoreVersion  int
	LyricsRescoreRevision int
}

// packedReading 假名与读音。
type packedReading struct {
	LyricsRoma            bodyText
	LyricsKanaChecked     int
	LyricsRomaExportRules int
	LyricsKana            string
	LyricsKanaRomaFor     string
	LyricsWordLookup      string
	LyricsKanaUser        string
	LyricsRomaUser        string
	LyricsRomaExport      *string
	LyricsRomaExportSrc   uint32
}

// packedRetry 补搜、重试的次数和时刻。
type packedRetry struct {
	LyricsRetryTS            int64
	LyricsRetryCount         int
	LyricsFillTS             int64
	LyricsFillCount          int
	PeripheralRetryCount     int
	PeripheralTS             int64
	InstrumentalRecheckCount int
	PeripheralPending        bool
}

// packedTranslation 译文。
type packedTranslation struct {
	LyricsTr              bodyText
	LyricsTrLang          string
	LyricsTrSource        string
	TranslationRetryCount int
	TranslationTS         int64
	TranslationLang       string
}

// packedPlayers 哪些播放器放过、各家自己的编号。
type packedPlayers struct {
	Players        []string
	PlayerSongIDs  map[string]string
	PlayerAlbumIDs map[string]string
	Reported       map[string]reportedName
	PlayerCovers   map[string]string
	PlayerLyrics   map[string]playerLyricsAlt
	PlayerSpoken   bool
}

// packedTracks 平台上的曲目、专辑、艺人编号。
type packedTracks struct {
	SpotifyTrackID   string
	SpotifyCanvasURL string
	SpotifyAlbumID   string
	SpotifyArtistID  string
	KKBOXURL         string
	KKBOXAlbumID     string
	KKBOXArtistID    string
	AmazonURL        string
	AmazonAlbumASIN  string
	AmazonArtistASIN string
	SodaURL          string
	SodaAlbumID      string
	SodaArtistID     string
	KugouURL         string
	KuwoURL          string
	StreetVoiceURL   string
	VideoFrameURL    string
}

// packedYouTube YouTube Music。
type packedYouTube struct {
	YouTubeMusicURL       string
	YouTubeMusicAlbum     string
	YouTubeMusicAlbumLang string
	YouTubeMusicAlbumRev  int
	YouTubeMusicAlbumID   string
	YouTubeMusicArtistID  string
	LyricsNativeVideoID   string
	YouTubeMusicLinkOnly  bool
	YouTubeMusicMV        bool
}

// packedCover 封面升级与公开地址。
type packedCover struct {
	PublicCoverURL         string
	PublicCoverFor         string
	CoverUpgradeCheckTS    int64
	CoverUpgradeCheckRules int
	CoverMissingRetryRules int
	CoverAppleAlbumCheckTS int64
	CoverSettleCheckTS     int64
	CoverSettleCheckFor    string
}

// packedAsked 查了哪些源、哪些没查。
type packedAsked struct {
	LyricsSourcesEnabled []string
	LyricsSourcesSkipped []string
}

// packedRare 几乎没有条目用到的。
type packedRare struct {
	PlainLyrics               bodyText
	PlainLyricsSource         string
	PlainLyricsCredit         lyricsCreditRecord
	LyricsCredit              lyricsCreditRecord
	LyricsRefetch             lyricsRefetchRecord
	LyricsPluginMajors        map[string]int
	LyricsListedAlbum         string
	LyricsSearchTitle         string
	LyricsTrShelf             map[string]shelvedTranslation
	NeteaseRejected           string
	CanonicalArtistSource     string
	InferredArtist            string
	InferredAlbum             string
	LyricsSourceURL           string
	LyricsSourceChoice        string
	ManualPickSHA             string
	LyricsConfirmedSHA        string
	SongShare                 int
	LyricsEntityOrigin        string
	CanonicalArtist           string
	LyricsBG                  bodyText
	MotionCoverFor            string
	CoverSettled              string
	Unknown                   map[string]json.RawMessage
	ManualLyrics              bool
	InstrumentalCleared       bool
	InstrumentalOneSource     bool
	LyricsDecisionAppliedSame bool
}

func packEntry(in *enrichEntry) *packedEntry {
	e := *in
	forCover := e.CoverURL != "" && e.MotionCoverFor == e.CoverURL
	if forCover {
		e.MotionCoverFor = ""
	}
	settled := e.CoverURL != "" && e.CoverSettled == e.CoverURL
	if settled {
		e.CoverSettled = ""
	}
	p := &packedEntry{
		motionForCover:         forCover,
		settledCover:           settled,
		CoverURL:               e.CoverURL,
		AccentColor:            e.AccentColor,
		NeteaseURL:             e.NeteaseURL,
		AppleURL:               e.AppleURL,
		QQURL:                  e.QQURL,
		QQAlbumMid:             e.QQAlbumMid,
		QQSingerMid:            e.QQSingerMid,
		SpotifyURL:             e.SpotifyURL,
		Lyrics:                 e.Lyrics,
		LyricsYRC:              e.LyricsYRC,
		LyricsBGChecked:        e.LyricsBGChecked,
		LyricsSongwriters:      e.LyricsSongwriters,
		SongLanguage:           e.SongLanguage,
		CoverSource:            e.CoverSource,
		LyricsSource:           e.LyricsSource,
		LyricsOrigin:           e.LyricsOrigin,
		CoverAlbum:             e.CoverAlbum,
		LyricsScore:            e.LyricsScore,
		LyricsSourcesSeen:      e.LyricsSourcesSeen,
		LyricsSourcesResponded: e.LyricsSourcesResponded,
		LyricsDecision:         e.LyricsDecision,
		LyricsDecisionApplied:  e.LyricsDecisionApplied,
		ResolvedDurationSecs:   e.ResolvedDurationSecs,
		LyricsScoringVersion:   e.LyricsScoringVersion,
		LyricsScoringRevision:  e.LyricsScoringRevision,
		DurationSecs:           e.DurationSecs,
		TS:                     e.TS,
		ISRCs:                  e.ISRCs,
		ISRCLevels:             e.ISRCLevels,
		ISRCLookup:             e.ISRCLookup,
		Song:                   e.Song,
		BodyCRC:                e.BodyCRC,
		MotionCoverChecked:     e.MotionCoverChecked,
		BodyFields:             e.BodyFields,
		Instrumental:           e.Instrumental,
	}
	if e.MotionCoverURL != "" ||
		e.MotionPreviewURL != "" ||
		e.MotionCoverSources != "" ||
		e.MotionCoverIdentityVerified {
		p.motion = &packedMotion{
			MotionCoverURL:              e.MotionCoverURL,
			MotionPreviewURL:            e.MotionPreviewURL,
			MotionCoverSources:          e.MotionCoverSources,
			MotionCoverIdentityVerified: e.MotionCoverIdentityVerified,
		}
	}
	if e.LyricsRescoreCount != 0 ||
		e.LyricsRescoreTS != 0 ||
		e.LyricsRescoreVersion != 0 ||
		e.LyricsRescoreRevision != 0 {
		p.rescore = &packedRescore{
			LyricsRescoreCount:    e.LyricsRescoreCount,
			LyricsRescoreTS:       e.LyricsRescoreTS,
			LyricsRescoreVersion:  e.LyricsRescoreVersion,
			LyricsRescoreRevision: e.LyricsRescoreRevision,
		}
	}
	if !e.LyricsRoma.IsZero() ||
		e.LyricsKanaChecked != 0 ||
		e.LyricsRomaExportSrc != 0 ||
		e.LyricsRomaExportRules != 0 ||
		e.LyricsKana != "" ||
		e.LyricsKanaRomaFor != "" ||
		e.LyricsWordLookup != "" ||
		e.LyricsKanaUser != "" ||
		e.LyricsRomaUser != "" ||
		e.LyricsRomaExport != nil {
		p.reading = &packedReading{
			LyricsRoma:            e.LyricsRoma,
			LyricsKanaChecked:     e.LyricsKanaChecked,
			LyricsRomaExportSrc:   e.LyricsRomaExportSrc,
			LyricsRomaExportRules: e.LyricsRomaExportRules,
			LyricsKana:            e.LyricsKana,
			LyricsKanaRomaFor:     e.LyricsKanaRomaFor,
			LyricsWordLookup:      e.LyricsWordLookup,
			LyricsKanaUser:        e.LyricsKanaUser,
			LyricsRomaUser:        e.LyricsRomaUser,
			LyricsRomaExport:      e.LyricsRomaExport,
		}
	}
	if e.LyricsRetryTS != 0 ||
		e.LyricsRetryCount != 0 ||
		e.LyricsFillTS != 0 ||
		e.LyricsFillCount != 0 ||
		e.PeripheralRetryCount != 0 ||
		e.PeripheralTS != 0 ||
		e.PeripheralPending ||
		e.InstrumentalRecheckCount != 0 {
		p.retry = &packedRetry{
			LyricsRetryTS:            e.LyricsRetryTS,
			LyricsRetryCount:         e.LyricsRetryCount,
			LyricsFillTS:             e.LyricsFillTS,
			LyricsFillCount:          e.LyricsFillCount,
			PeripheralRetryCount:     e.PeripheralRetryCount,
			PeripheralTS:             e.PeripheralTS,
			PeripheralPending:        e.PeripheralPending,
			InstrumentalRecheckCount: e.InstrumentalRecheckCount,
		}
	}
	if !e.LyricsTr.IsZero() ||
		e.LyricsTrLang != "" ||
		e.LyricsTrSource != "" ||
		e.TranslationRetryCount != 0 ||
		e.TranslationTS != 0 ||
		e.TranslationLang != "" {
		p.translation = &packedTranslation{
			LyricsTr:              e.LyricsTr,
			LyricsTrLang:          e.LyricsTrLang,
			LyricsTrSource:        e.LyricsTrSource,
			TranslationRetryCount: e.TranslationRetryCount,
			TranslationTS:         e.TranslationTS,
			TranslationLang:       e.TranslationLang,
		}
	}
	if e.Players != nil ||
		e.PlayerSongIDs != nil ||
		e.PlayerAlbumIDs != nil ||
		e.PlayerSpoken ||
		e.Reported != nil ||
		e.PlayerCovers != nil ||
		e.PlayerLyrics != nil {
		p.players = &packedPlayers{
			Players:        e.Players,
			PlayerSongIDs:  e.PlayerSongIDs,
			PlayerAlbumIDs: e.PlayerAlbumIDs,
			PlayerSpoken:   e.PlayerSpoken,
			Reported:       e.Reported,
			PlayerCovers:   e.PlayerCovers,
			PlayerLyrics:   e.PlayerLyrics,
		}
	}
	if e.SpotifyTrackID != "" ||
		e.SpotifyCanvasURL != "" ||
		e.SpotifyAlbumID != "" ||
		e.SpotifyArtistID != "" ||
		e.KKBOXURL != "" ||
		e.KKBOXAlbumID != "" ||
		e.KKBOXArtistID != "" ||
		e.AmazonURL != "" ||
		e.AmazonAlbumASIN != "" ||
		e.AmazonArtistASIN != "" ||
		e.SodaURL != "" ||
		e.SodaAlbumID != "" ||
		e.SodaArtistID != "" ||
		e.KugouURL != "" ||
		e.KuwoURL != "" ||
		e.StreetVoiceURL != "" ||
		e.VideoFrameURL != "" {
		p.tracks = &packedTracks{
			SpotifyTrackID:   e.SpotifyTrackID,
			SpotifyCanvasURL: e.SpotifyCanvasURL,
			SpotifyAlbumID:   e.SpotifyAlbumID,
			SpotifyArtistID:  e.SpotifyArtistID,
			KKBOXURL:         e.KKBOXURL,
			KKBOXAlbumID:     e.KKBOXAlbumID,
			KKBOXArtistID:    e.KKBOXArtistID,
			AmazonURL:        e.AmazonURL,
			AmazonAlbumASIN:  e.AmazonAlbumASIN,
			AmazonArtistASIN: e.AmazonArtistASIN,
			SodaURL:          e.SodaURL,
			SodaAlbumID:      e.SodaAlbumID,
			SodaArtistID:     e.SodaArtistID,
			KugouURL:         e.KugouURL,
			KuwoURL:          e.KuwoURL,
			StreetVoiceURL:   e.StreetVoiceURL,
			VideoFrameURL:    e.VideoFrameURL,
		}
	}
	if e.YouTubeMusicURL != "" ||
		e.YouTubeMusicLinkOnly ||
		e.YouTubeMusicAlbum != "" ||
		e.YouTubeMusicMV ||
		e.YouTubeMusicAlbumLang != "" ||
		e.YouTubeMusicAlbumRev != 0 ||
		e.YouTubeMusicAlbumID != "" ||
		e.YouTubeMusicArtistID != "" ||
		e.LyricsNativeVideoID != "" {
		p.youtube = &packedYouTube{
			YouTubeMusicURL:       e.YouTubeMusicURL,
			YouTubeMusicLinkOnly:  e.YouTubeMusicLinkOnly,
			YouTubeMusicAlbum:     e.YouTubeMusicAlbum,
			YouTubeMusicMV:        e.YouTubeMusicMV,
			YouTubeMusicAlbumLang: e.YouTubeMusicAlbumLang,
			YouTubeMusicAlbumRev:  e.YouTubeMusicAlbumRev,
			YouTubeMusicAlbumID:   e.YouTubeMusicAlbumID,
			YouTubeMusicArtistID:  e.YouTubeMusicArtistID,
			LyricsNativeVideoID:   e.LyricsNativeVideoID,
		}
	}
	if e.PublicCoverURL != "" ||
		e.PublicCoverFor != "" ||
		e.CoverUpgradeCheckTS != 0 ||
		e.CoverUpgradeCheckRules != 0 ||
		e.CoverMissingRetryRules != 0 ||
		e.CoverAppleAlbumCheckTS != 0 ||
		e.CoverSettleCheckTS != 0 ||
		e.CoverSettleCheckFor != "" {
		p.cover = &packedCover{
			PublicCoverURL:         e.PublicCoverURL,
			PublicCoverFor:         e.PublicCoverFor,
			CoverUpgradeCheckTS:    e.CoverUpgradeCheckTS,
			CoverUpgradeCheckRules: e.CoverUpgradeCheckRules,
			CoverMissingRetryRules: e.CoverMissingRetryRules,
			CoverAppleAlbumCheckTS: e.CoverAppleAlbumCheckTS,
			CoverSettleCheckTS:     e.CoverSettleCheckTS,
			CoverSettleCheckFor:    e.CoverSettleCheckFor,
		}
	}
	if e.LyricsSourcesEnabled != nil ||
		e.LyricsSourcesSkipped != nil {
		p.asked = &packedAsked{
			LyricsSourcesEnabled: e.LyricsSourcesEnabled,
			LyricsSourcesSkipped: e.LyricsSourcesSkipped,
		}
	}
	if !e.PlainLyrics.IsZero() ||
		e.PlainLyricsSource != "" ||
		e.PlainLyricsCredit != (lyricsCreditRecord{}) ||
		e.LyricsCredit != (lyricsCreditRecord{}) ||
		e.LyricsRefetch != (lyricsRefetchRecord{}) ||
		e.LyricsPluginMajors != nil ||
		e.LyricsListedAlbum != "" ||
		e.LyricsSearchTitle != "" ||
		e.LyricsTrShelf != nil ||
		e.NeteaseRejected != "" ||
		e.CanonicalArtistSource != "" ||
		e.InferredArtist != "" ||
		e.InferredAlbum != "" ||
		e.LyricsSourceURL != "" ||
		e.LyricsSourceChoice != "" ||
		e.ManualPickSHA != "" ||
		e.LyricsConfirmedSHA != "" ||
		e.SongShare != 0 ||
		e.LyricsEntityOrigin != "" ||
		e.CanonicalArtist != "" ||
		e.ManualLyrics ||
		e.InstrumentalCleared ||
		e.InstrumentalOneSource ||
		!e.LyricsBG.IsZero() ||
		e.MotionCoverFor != "" ||
		e.CoverSettled != "" ||
		e.LyricsDecisionAppliedSame ||
		e.Unknown != nil {
		p.rare = &packedRare{
			PlainLyrics:               e.PlainLyrics,
			PlainLyricsSource:         e.PlainLyricsSource,
			PlainLyricsCredit:         e.PlainLyricsCredit,
			LyricsCredit:              e.LyricsCredit,
			LyricsRefetch:             e.LyricsRefetch,
			LyricsPluginMajors:        e.LyricsPluginMajors,
			LyricsListedAlbum:         e.LyricsListedAlbum,
			LyricsSearchTitle:         e.LyricsSearchTitle,
			LyricsTrShelf:             e.LyricsTrShelf,
			NeteaseRejected:           e.NeteaseRejected,
			CanonicalArtistSource:     e.CanonicalArtistSource,
			InferredArtist:            e.InferredArtist,
			InferredAlbum:             e.InferredAlbum,
			LyricsSourceURL:           e.LyricsSourceURL,
			LyricsSourceChoice:        e.LyricsSourceChoice,
			ManualPickSHA:             e.ManualPickSHA,
			LyricsConfirmedSHA:        e.LyricsConfirmedSHA,
			SongShare:                 e.SongShare,
			LyricsEntityOrigin:        e.LyricsEntityOrigin,
			CanonicalArtist:           e.CanonicalArtist,
			ManualLyrics:              e.ManualLyrics,
			InstrumentalCleared:       e.InstrumentalCleared,
			InstrumentalOneSource:     e.InstrumentalOneSource,
			LyricsBG:                  e.LyricsBG,
			MotionCoverFor:            e.MotionCoverFor,
			CoverSettled:              e.CoverSettled,
			LyricsDecisionAppliedSame: e.LyricsDecisionAppliedSame,
			Unknown:                   e.Unknown,
		}
	}
	return p
}

func (p *packedEntry) unpack() enrichEntry {
	e := enrichEntry{
		CoverURL:               p.CoverURL,
		AccentColor:            p.AccentColor,
		NeteaseURL:             p.NeteaseURL,
		AppleURL:               p.AppleURL,
		QQURL:                  p.QQURL,
		QQAlbumMid:             p.QQAlbumMid,
		QQSingerMid:            p.QQSingerMid,
		SpotifyURL:             p.SpotifyURL,
		Lyrics:                 p.Lyrics,
		LyricsYRC:              p.LyricsYRC,
		LyricsBGChecked:        p.LyricsBGChecked,
		LyricsSongwriters:      p.LyricsSongwriters,
		SongLanguage:           p.SongLanguage,
		CoverSource:            p.CoverSource,
		LyricsSource:           p.LyricsSource,
		LyricsOrigin:           p.LyricsOrigin,
		CoverAlbum:             p.CoverAlbum,
		LyricsScore:            p.LyricsScore,
		LyricsSourcesSeen:      p.LyricsSourcesSeen,
		LyricsSourcesResponded: p.LyricsSourcesResponded,
		LyricsDecision:         p.LyricsDecision,
		LyricsDecisionApplied:  p.LyricsDecisionApplied,
		ResolvedDurationSecs:   p.ResolvedDurationSecs,
		LyricsScoringVersion:   p.LyricsScoringVersion,
		LyricsScoringRevision:  p.LyricsScoringRevision,
		DurationSecs:           p.DurationSecs,
		TS:                     p.TS,
		ISRCs:                  p.ISRCs,
		ISRCLevels:             p.ISRCLevels,
		ISRCLookup:             p.ISRCLookup,
		Song:                   p.Song,
		BodyCRC:                p.BodyCRC,
		MotionCoverChecked:     p.MotionCoverChecked,
		BodyFields:             p.BodyFields,
		Instrumental:           p.Instrumental,
	}
	if g := p.motion; g != nil {
		e.MotionCoverURL = g.MotionCoverURL
		e.MotionPreviewURL = g.MotionPreviewURL
		e.MotionCoverSources = g.MotionCoverSources
		e.MotionCoverIdentityVerified = g.MotionCoverIdentityVerified
	}
	if g := p.rescore; g != nil {
		e.LyricsRescoreCount = g.LyricsRescoreCount
		e.LyricsRescoreTS = g.LyricsRescoreTS
		e.LyricsRescoreVersion = g.LyricsRescoreVersion
		e.LyricsRescoreRevision = g.LyricsRescoreRevision
	}
	if g := p.reading; g != nil {
		e.LyricsRoma = g.LyricsRoma
		e.LyricsKanaChecked = g.LyricsKanaChecked
		e.LyricsRomaExportSrc = g.LyricsRomaExportSrc
		e.LyricsRomaExportRules = g.LyricsRomaExportRules
		e.LyricsKana = g.LyricsKana
		e.LyricsKanaRomaFor = g.LyricsKanaRomaFor
		e.LyricsWordLookup = g.LyricsWordLookup
		e.LyricsKanaUser = g.LyricsKanaUser
		e.LyricsRomaUser = g.LyricsRomaUser
		e.LyricsRomaExport = g.LyricsRomaExport
	}
	if g := p.retry; g != nil {
		e.LyricsRetryTS = g.LyricsRetryTS
		e.LyricsRetryCount = g.LyricsRetryCount
		e.LyricsFillTS = g.LyricsFillTS
		e.LyricsFillCount = g.LyricsFillCount
		e.PeripheralRetryCount = g.PeripheralRetryCount
		e.PeripheralTS = g.PeripheralTS
		e.PeripheralPending = g.PeripheralPending
		e.InstrumentalRecheckCount = g.InstrumentalRecheckCount
	}
	if g := p.translation; g != nil {
		e.LyricsTr = g.LyricsTr
		e.LyricsTrLang = g.LyricsTrLang
		e.LyricsTrSource = g.LyricsTrSource
		e.TranslationRetryCount = g.TranslationRetryCount
		e.TranslationTS = g.TranslationTS
		e.TranslationLang = g.TranslationLang
	}
	if g := p.players; g != nil {
		e.Players = g.Players
		e.PlayerSongIDs = g.PlayerSongIDs
		e.PlayerAlbumIDs = g.PlayerAlbumIDs
		e.PlayerSpoken = g.PlayerSpoken
		e.Reported = g.Reported
		e.PlayerCovers = g.PlayerCovers
		e.PlayerLyrics = g.PlayerLyrics
	}
	if g := p.tracks; g != nil {
		e.SpotifyTrackID = g.SpotifyTrackID
		e.SpotifyCanvasURL = g.SpotifyCanvasURL
		e.SpotifyAlbumID = g.SpotifyAlbumID
		e.SpotifyArtistID = g.SpotifyArtistID
		e.KKBOXURL = g.KKBOXURL
		e.KKBOXAlbumID = g.KKBOXAlbumID
		e.KKBOXArtistID = g.KKBOXArtistID
		e.AmazonURL = g.AmazonURL
		e.AmazonAlbumASIN = g.AmazonAlbumASIN
		e.AmazonArtistASIN = g.AmazonArtistASIN
		e.SodaURL = g.SodaURL
		e.SodaAlbumID = g.SodaAlbumID
		e.SodaArtistID = g.SodaArtistID
		e.KugouURL = g.KugouURL
		e.KuwoURL = g.KuwoURL
		e.StreetVoiceURL = g.StreetVoiceURL
		e.VideoFrameURL = g.VideoFrameURL
	}
	if g := p.youtube; g != nil {
		e.YouTubeMusicURL = g.YouTubeMusicURL
		e.YouTubeMusicLinkOnly = g.YouTubeMusicLinkOnly
		e.YouTubeMusicAlbum = g.YouTubeMusicAlbum
		e.YouTubeMusicMV = g.YouTubeMusicMV
		e.YouTubeMusicAlbumLang = g.YouTubeMusicAlbumLang
		e.YouTubeMusicAlbumRev = g.YouTubeMusicAlbumRev
		e.YouTubeMusicAlbumID = g.YouTubeMusicAlbumID
		e.YouTubeMusicArtistID = g.YouTubeMusicArtistID
		e.LyricsNativeVideoID = g.LyricsNativeVideoID
	}
	if g := p.cover; g != nil {
		e.PublicCoverURL = g.PublicCoverURL
		e.PublicCoverFor = g.PublicCoverFor
		e.CoverUpgradeCheckTS = g.CoverUpgradeCheckTS
		e.CoverUpgradeCheckRules = g.CoverUpgradeCheckRules
		e.CoverMissingRetryRules = g.CoverMissingRetryRules
		e.CoverAppleAlbumCheckTS = g.CoverAppleAlbumCheckTS
		e.CoverSettleCheckTS = g.CoverSettleCheckTS
		e.CoverSettleCheckFor = g.CoverSettleCheckFor
	}
	if g := p.asked; g != nil {
		e.LyricsSourcesEnabled = g.LyricsSourcesEnabled
		e.LyricsSourcesSkipped = g.LyricsSourcesSkipped
	}
	if g := p.rare; g != nil {
		e.PlainLyrics = g.PlainLyrics
		e.PlainLyricsSource = g.PlainLyricsSource
		e.PlainLyricsCredit = g.PlainLyricsCredit
		e.LyricsCredit = g.LyricsCredit
		e.LyricsRefetch = g.LyricsRefetch
		e.LyricsPluginMajors = g.LyricsPluginMajors
		e.LyricsListedAlbum = g.LyricsListedAlbum
		e.LyricsSearchTitle = g.LyricsSearchTitle
		e.LyricsTrShelf = g.LyricsTrShelf
		e.NeteaseRejected = g.NeteaseRejected
		e.CanonicalArtistSource = g.CanonicalArtistSource
		e.InferredArtist = g.InferredArtist
		e.InferredAlbum = g.InferredAlbum
		e.LyricsSourceURL = g.LyricsSourceURL
		e.LyricsSourceChoice = g.LyricsSourceChoice
		e.ManualPickSHA = g.ManualPickSHA
		e.LyricsConfirmedSHA = g.LyricsConfirmedSHA
		e.SongShare = g.SongShare
		e.LyricsEntityOrigin = g.LyricsEntityOrigin
		e.CanonicalArtist = g.CanonicalArtist
		e.ManualLyrics = g.ManualLyrics
		e.InstrumentalCleared = g.InstrumentalCleared
		e.InstrumentalOneSource = g.InstrumentalOneSource
		e.LyricsBG = g.LyricsBG
		e.MotionCoverFor = g.MotionCoverFor
		e.CoverSettled = g.CoverSettled
		e.LyricsDecisionAppliedSame = g.LyricsDecisionAppliedSame
		e.Unknown = g.Unknown
	}
	if p.motionForCover {
		e.MotionCoverFor = p.CoverURL
	}
	if p.settledCover {
		e.CoverSettled = p.CoverURL
	}
	return e
}
