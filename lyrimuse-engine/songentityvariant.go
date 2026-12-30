package main

import (
	"math"
	"net/url"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
)

// songIDLevel:一个 id(或 ISRC)从哪来的。播放器给的就是用户耳朵里那一条;检索配的可能配到别的版本、别的曲目。
type songIDLevel int

const (
	songIDSearched songIDLevel = 1 // 检索配的
	songIDVerified songIDLevel = 2 // 过了时长闸、版本词对得上
	songIDPlayer   songIDLevel = 3 // 播放器给的
)

func (l songIDLevel) String() string {
	switch l {
	case songIDPlayer:
		return "player"
	case songIDVerified:
		return "verified"
	default:
		return "searched"
	}
}

// 各种 id 的命名空间。
const (
	songIDISRC         = "isrc"
	songIDSpotifyTrack = "spotify_track"
	songIDAmazonASIN   = "amazon_asin"
	songIDKKBOXSong    = "kkbox_song"
	songIDSodaTrack    = "soda_track"
	songIDYouTubeVideo = "youtube_video"
	songIDAppleSong    = "apple_song"
	songIDNeteaseSong  = "netease_song"
	songIDQQSong       = "qq_song"
	// 在 Apple Music、QQ 音乐、网易云、酷狗里放的那一首,播放器自己报的歌曲 id(条目的 PlayerSongIDs,18 章决策 65、69)。前三家的
	// 同一个 id 另外照旧放进上面检索那三种,跟只有检索 id 的写法之间照旧过检索 id 的闸;酷狗没有检索配的 id。
	songIDAppleSongPlayer   = "apple_song_player"
	songIDNeteaseSongPlayer = "netease_song_player"
	songIDQQSongPlayer      = "qq_song_player"
	songIDKugouSongPlayer   = "kugou_song_player"
)

// songPlayerSongIDNamespaces:PlayerSongIDs 的播放器 → 检索那一种命名空间(没有的是空串)、播放器报的那一种命名空间。
var songPlayerSongIDNamespaces = []struct{ bundleID, searched, player string }{
	{appleMusicBundleID, songIDAppleSong, songIDAppleSongPlayer},
	{neteaseMusicBundleID, songIDNeteaseSong, songIDNeteaseSongPlayer},
	{qqMusicBundleID, songIDQQSong, songIDQQSongPlayer},
	{kugouMusicBundleID, "", songIDKugouSongPlayer},
}

type songGradedID struct {
	ns, id string
	level  songIDLevel
}

// songVocals:有没有人声。不当合并证据,只给否决用。
type songVocals int

const (
	songVocalsUnknown songVocals = iota
	songVocalsNone
	songVocalsPresent
)

// songVariant:建实体表要用的一条写法(enrich 缓存的一条)的字段,锁内从条目摘出来,建表在锁外算。
type songVariant struct {
	key                  string
	artist, title, album string // 键里的三段;歌名去掉了 ~durN 变体位标记
	primary              string // 主歌手:合唱、feat. 取第一位(artistCreditPrimary)
	family               string // 写法族歌名键(songFamilyTitle)
	bare                 string // 去掉结尾说明括号后的写法族歌名键(songBareTitle)
	han                  bool   // 主标题含汉字 / 假名(songCoreTitle)
	tailed               bool   // 主标题之外还带括号 / 方括号 / 破折号尾巴(目录噪音不算)
	durationSecs         float64
	resolvedSecs         float64
	versionTags          map[string]bool
	instrumentalVersion  bool // 歌名或专辑带伴奏 / 纯音乐 / Instrumental 限定词
	instrumental         bool // 条目标了纯音乐
	ids                  []songGradedID
	albums               map[string]string // 平台 → 专辑 id;跟 ids 里同一平台的曲目 id 配对,给「同一张专辑里歌曲 id 不同」用
	lyrics, yrc          bodyText
	lyricsSource         string
	manual               bool
	pinned               bool
	// applied:采用的那份解析决策(只有顶层字段,候选明细在旁路文件里)。整库建表时不留它,要用时从 packed 现取(appliedDecision)。
	applied *lyricsDecision
	// packed:这条写法在快照里的那一条。整库建表(songEntitySource.variants)才有。evPacked:evLatest / evApplied 也从它现取。
	packed   *packedEntry
	evPacked bool
	// ev*:证据与否决看的那份歌词:这条写法自己得来的。歌词还是同步写进来的副本时换成同步之前那份(songUseOwnLyrics),
	// 不然同一组同步之后两份一字不差,「两份歌词各自独立」那几样证据就没了,组和实体跟着拆开、来回翻(18 章决策 59)。
	// lyrics / yrc / lyricsSource / applied 是现在这一份,同步规划、报告看它们。
	evLyrics, evYRC     bodyText
	evSource            string
	evTrusted           bool
	evLatest, evApplied *lyricsDecision

	// 建表时按需算、算一次留着。
	// registered:检索 id(「netease_song:<id>」)→ 平台给这个 id 登记的歌名;对不上号的不在里面。winnerTitle:当前这份
	// 歌词的候选在源那边的歌名,不知道为空。都从解析决策的候选里取(loadDecisionTitles)。
	titlesDone   bool
	registered   map[string]string
	winnerTitle  string
	vocalsDone   bool
	vocals       songVocals
	shinglesDone bool
	shingles     songHashSet // 正文三元组,用完由 releaseLyricsEvidence 放掉;正文够不上 songLyricsMinTokens 时为 nil
	words        songHashSet // 正文词元集合
	timelineDone bool
	timeline     []timelineLine

	// catalogNames:各平台目录给这条写法登记的名字(Apple 各区、网易云登记名与别名),核对过这条写法的链接之后才挂上
	// (attachAppleNames、attachNeteaseNames)。audioLocale:Apple 的演唱语种;带 Spotify 曲目 id 的换成 Spotify 本机元数据里的
	// 演唱语言(attachSpotifyLanguages)。
	catalogNames []songCatalogName
	audioLocale  string
	// playerExplicitness:播放器给的删减标记(explicit / clean),歌名、专辑名没标明时删减版否决用它(explicitness,
	// 18 章决策 68):Apple Music 播放器报的那一首的 contentRating(attachAppleNames)、Spotify 元数据的 explicit
	// (attachSpotifyExplicit)。
	playerExplicitness string
	// vocalsByLocale:vocalsKind 的结论是按 audioLocale 下的(不是纯音乐标记、版本词或歌词)。
	vocalsByLocale bool
}

var songDurVariantRe = lazyRE(`~dur\d+$`)

// songVariantOf 从一条缓存条目摘出建表要用的字段。
func songVariantOf(key string, e enrichEntry, pinned bool) songVariant {
	artist, title, album := splitEnrichKey(key)
	title = songDurVariantRe.ReplaceAllString(title, "")
	core := songCoreTitle(title)
	v := songVariant{
		key:                 key,
		artist:              artist,
		title:               title,
		album:               album,
		primary:             artistCreditPrimary(artist),
		family:              songFamilyTitle(title),
		bare:                songBareTitle(title),
		han:                 songContainsHanLike(core),
		durationSecs:        math.Max(e.DurationSecs, 0),
		resolvedSecs:        math.Max(e.ResolvedDurationSecs, 0),
		versionTags:         recordingVersionTags(title, album),
		instrumentalVersion: localIsInstrumentalVersion(title, album),
		instrumental:        e.Instrumental,
		lyrics:              e.Lyrics,
		yrc:                 e.LyricsYRC,
		lyricsSource:        e.LyricsSource,
		manual:              e.ManualLyrics,
		pinned:              pinned,
		applied:             e.LyricsDecisionApplied,
	}
	addAlbum := func(ns, id string) {
		if v.albums == nil {
			v.albums = map[string]string{}
		}
		v.albums[ns] = id
	}
	v.tailed = songFamilyTitle(core) != v.family
	v.setEvidenceLyrics(e)
	v.ids = songVariantIDs(e, len(v.versionTags) == 0)
	if s := strconv.FormatInt(motionCoverAlbumIDFromAppleURL(e.AppleURL), 10); s != "0" {
		addAlbum(songIDAppleSong, s)
	}
	for ns, album := range map[string]string{
		songIDSpotifyTrack: e.SpotifyAlbumID, songIDQQSong: e.QQAlbumMid, songIDAmazonASIN: e.AmazonAlbumASIN,
		songIDKKBOXSong: e.KKBOXAlbumID, songIDSodaTrack: e.SodaAlbumID,
	} {
		if album != "" {
			addAlbum(ns, album)
		}
	}
	// 播放器报的那一首所在的专辑挂在播放器那一种命名空间上,跟歌曲 id 成对的才算(18 章决策 67)。
	for _, ns := range songPlayerSongIDNamespaces {
		if album := e.PlayerAlbumIDs[ns.bundleID]; album != "" && e.PlayerSongIDs[ns.bundleID] != "" {
			addAlbum(ns.player, album)
		}
	}
	return v
}

// songVariantIDs:条目上的各种 id,带来源级别。存量没有来路记录,按字段的写入点定级:Spotify 曲目 id、Amazon ASIN、
// KKBOX、汽水、YouTube 的 id 只由用那个播放器放时写入,算 player;Apple、网易云、QQ 的链接是检索配的(Apple 那一栏
// 也会被换成播放时核对过的目录锚点,存量分不出来),算 searched。ISRC 也不记来路:写法没有版本词时,检索配上的号
// 多半就是它这一版的,算 verified;有版本词的(Live、Remix、伴奏……)常被配上原版的号,算 searched,不当证据。
// plainVersion:写法的歌名、专辑没有版本词。
func songVariantIDs(e enrichEntry, plainVersion bool) []songGradedID {
	var room [16]songGradedID
	out := room[:0]
	add := func(ns, id string, level songIDLevel) {
		if id != "" {
			out = append(out, songGradedID{ns: ns, id: id, level: level})
		}
	}
	isrcLevel := songIDSearched
	if plainVersion {
		isrcLevel = songIDVerified
	}
	recorded := map[string]songIDLevel{isrcLevelPlayer: songIDPlayer, isrcLevelVerified: songIDVerified, isrcLevelSearched: songIDSearched}
	seen := map[string]bool{}
	for _, raw := range e.ISRCs {
		if code := normalizeISRC(raw); code != "" && !seen[code] {
			seen[code] = true
			level, ok := recorded[e.ISRCLevels[code]]
			if !ok {
				level = isrcLevel
			}
			add(songIDISRC, code, level)
		}
	}
	if len(e.SpotifyTrackID) == 22 {
		add(songIDSpotifyTrack, e.SpotifyTrackID, songIDPlayer)
	}
	add(songIDAmazonASIN, amazonASINFromTrackURL(e.AmazonURL), songIDPlayer)
	add(songIDKKBOXSong, songKKBOXSongID(e.KKBOXURL), songIDPlayer)
	add(songIDSodaTrack, songSodaTrackID(e.SodaURL), songIDPlayer)
	if !e.YouTubeMusicMV {
		add(songIDYouTubeVideo, songYouTubeVideoID(e.YouTubeMusicURL), songIDPlayer)
	}
	add(songIDAppleSong, appleCatalogIDFromURL(e.AppleURL), songIDSearched)
	add(songIDNeteaseSong, neteaseSongIDFromURL(e.NeteaseURL), songIDSearched)
	add(songIDQQSong, qqMidFromURL(e.QQURL), songIDSearched)
	for _, ns := range songPlayerSongIDNamespaces {
		if id := e.PlayerSongIDs[ns.bundleID]; id != "" {
			if ns.searched != "" {
				add(ns.searched, id, songIDPlayer)
			}
			add(ns.player, id, songIDPlayer)
		}
	}
	if len(out) == 0 {
		return nil
	}
	return slices.Clone(out)
}

// setEvidenceLyrics:证据看的那份歌词取自 e(e 是这条写法自己的,或者同步之前的留底)。只有署名的歌词剥完不够
// songLyricsMinTokens,到比对时自然不参与,这里不另判。
func (v *songVariant) setEvidenceLyrics(e enrichEntry) {
	v.evLyrics, v.evYRC, v.evSource = e.Lyrics, e.LyricsYRC, e.LyricsSource
	v.evLatest, v.evApplied = e.LyricsDecision, e.LyricsDecisionApplied
	resolved := math.Max(e.ResolvedDurationSecs, 0)
	v.evTrusted = e.Lyrics.hasText() &&
		(v.durationSecs <= 0 || resolved <= 0 || math.Abs(v.durationSecs-resolved) <= songLyricsTrustToleranceSecs)
}

// releaseDecisions:解析决策不留在写法里,之后要用时从快照里的那一条 p 现取。几万条写法各带两份拆开的决策要占十几 MB,
// 用得着的只有凑成一组的那些。own:证据看的就是 p 自己那份歌词。
func (v *songVariant) releaseDecisions(p *packedEntry, own bool) {
	v.packed, v.applied = p, nil
	if own {
		v.evPacked, v.evLatest, v.evApplied = true, nil, nil
	}
}

// appliedDecision:采用的那份解析决策。
func (v *songVariant) appliedDecision() *lyricsDecision {
	if v.packed == nil {
		return v.applied
	}
	return v.packed.unpack().LyricsDecisionApplied
}

// evidenceDecisions:证据看的那份歌词的两槽解析决策。
func (v *songVariant) evidenceDecisions() (latest, applied *lyricsDecision) {
	if !v.evPacked {
		return v.evLatest, v.evApplied
	}
	e := v.packed.unpack()
	return e.LyricsDecision, e.LyricsDecisionApplied
}

// songUseOwnLyrics:证据看 key 这条写法自己得来的那份歌词(songOwnLyricsEntry)。
func songUseOwnLyrics(v *songVariant, e enrichEntry) {
	v.setEvidenceLyrics(songOwnLyricsEntry(v.key, e))
}

// songSharePreOf:key 这条写法的同步留底,歌词还是同步写进去那份时才有(songShareRestorable 读留底目录)。检查同步会不会改分组的
// 命令换成内存里模拟的留底(songentitysynccheckcli.go),不写盘。
var songSharePreOf = songShareRestorable

// songOwnLyricsEntry:e 的歌词还是同步写进来的那一份(手改副本、按组同步、跟着校准,有留底且指纹对得上)时,返回留底里同步
// 之前那份(setEvidenceLyrics 读的几样换掉,其余照 e);不是副本、留底读不到、或者之后这条写法自己又换过词时原样返回 e。
func songOwnLyricsEntry(key string, e enrichEntry) enrichEntry {
	if e.LyricsEntityOrigin == "" && (e.LyricsDecisionApplied == nil || e.LyricsDecisionApplied.Path != lyricsDecisionPathSongEntityShare) {
		return e
	}
	pre, ok := songSharePreOf(key, e)
	if !ok {
		return e
	}
	e.Lyrics, e.LyricsYRC, e.LyricsSource = pre.Lyrics, pre.LyricsYRC, pre.LyricsSource
	e.LyricsDecision, e.LyricsDecisionApplied, e.ResolvedDurationSecs = pre.LyricsDecision, pre.LyricsDecisionApplied, pre.ResolvedDurationSecs
	return e
}

// id:这条写法在某个命名空间下的 id(取第一个),没有返回空串。
func (v *songVariant) id(ns string) string {
	id, _ := v.gradedID(ns)
	return id
}

// gradedID:同 id,带上来源级别。
func (v *songVariant) gradedID(ns string) (string, songIDLevel) {
	for _, g := range v.ids {
		if g.ns == ns {
			return g.id, g.level
		}
	}
	return "", 0
}

// songKKBOXSongID:`https://www.kkbox.com/<地区>/<语言>/song/<id>` 里的 id。
func songKKBOXSongID(u string) string {
	if !strings.Contains(u, "kkbox.com") {
		return ""
	}
	_, after, ok := strings.Cut(u, "/song/")
	if !ok {
		return ""
	}
	id, _, _ := strings.Cut(after, "?")
	return strings.Trim(id, "/")
}

// songSodaTrackID:汽水分享页 `…?track_id=<id>` 里的 id。
func songSodaTrackID(u string) string {
	if u == "" {
		return ""
	}
	p, err := url.Parse(u)
	if err != nil {
		return ""
	}
	return p.Query().Get("track_id")
}

// songYouTubeVideoID:`https://music.youtube.com/watch?v=<id>` 里的 videoId。
func songYouTubeVideoID(u string) string {
	if !strings.Contains(u, "youtube.com") {
		return ""
	}
	p, err := url.Parse(u)
	if err != nil {
		return ""
	}
	return p.Query().Get("v")
}

// songFamilyTitle:写法族歌名键。剥掉结尾的目录噪音副题(feat. / with 署名、Remaster、Bonus Track、Explicit,
// 括号、方括号与破折号三种形态交替剥),再按 normLoose 折(繁简、大小写、变音,只留字母数字)。Live、Remix、
// 伴奏这类版本词留着。
func songFamilyTitle(title string) string {
	return normLoose(songStripTitleNoise(title))
}

// songBareTitle:先从结尾剥掉不是版本标注的括号(译名「(I Miss You)」、主题曲说明、「(with 某某)」),碰到版本词、明说第几个
// 的编号就停,再取写法族歌名键。「不散的筵席（I Miss You）」和「不散的筵席」相同;「Song (#6)」和「Song (#11)」、
// 「Song (唯Ver.)」和「Song (律Ver.)」括号留着,不同。跟 lyricSearchTitle 的差别只在「(with 某某)」:那边留着挑候选,这里剥掉。
// 歌名只剩配乐的通用叫法时影视出处也留着:「主題曲 (電影《甲》主題曲)」和「主題曲 (電影《乙》主題曲)」是两首。
func songBareTitle(title string) string {
	generic := isGenericCueTitle(title)
	return songFamilyTitle(trimTrailingBrackets(title, func(inner string) bool {
		return enrichKeyKeepsBracket(inner) || bracketHasStrongIdentifier(inner) || (generic && isFilmSourceSubtitle(inner))
	}))
}

var songDashSuffixRe = lazyRE(`\s+[-\x{2013}\x{2014}]\s+`)

// songStripTitleNoise:循环剥掉结尾的目录噪音副题。括号与方括号那一形态同 stripCatalogNoiseSubtitle;破折号尾巴
// (`Bad - 2012 Remaster`)两侧必须有空白、取最后一个分隔符,同 App 侧 PlayCountVariants.dashSuffixSplit。
func songStripTitleNoise(title string) string {
	t := stripCatalogNoiseSubtitle(title)
	for {
		base, sub, ok := songDashSplit(t)
		if !ok || !strippableSubtitle(base, sub) {
			return t
		}
		next := stripCatalogNoiseSubtitle(strings.TrimRight(base, " -–—:,、"))
		if next == "" || next == t {
			return t
		}
		t = next
	}
}

// songDashSplit:按最后一个两侧带空白的破折号切成主体与尾巴。
func songDashSplit(t string) (base, sub string, ok bool) {
	locs := songDashSuffixRe.FindAllStringIndex(t, -1)
	if len(locs) == 0 {
		return "", "", false
	}
	last := locs[len(locs)-1]
	base, sub = strings.TrimSpace(t[:last[0]]), strings.TrimSpace(t[last[1]:])
	return base, sub, base != "" && sub != ""
}

// songCoreTitle:剥掉结尾的括号 / 方括号 / 破折号副题(最多四层)之后的主标题。只给「这是不是中文名」「带不带尾巴」用。
// 同 App 侧 EnrichTitleAliases.coreTitle。
func songCoreTitle(title string) string {
	t := strings.TrimSpace(title)
	for range 4 {
		if base, ok := songSuffixSplit(t, ")）", "(（"); ok {
			t = base
			continue
		}
		if base, ok := songSuffixSplit(t, "]】", "[【"); ok {
			t = base
			continue
		}
		if base, _, ok := songDashSplit(t); ok {
			t = base
			continue
		}
		break
	}
	return t
}

// songSuffixSplit:t 以 closers 里的字符结尾时,按最后一个 openers 字符切出主体。主体或副题为空不算。
func songSuffixSplit(t, closers, openers string) (string, bool) {
	r := []rune(t)
	if len(r) == 0 || !strings.ContainsRune(closers, r[len(r)-1]) {
		return "", false
	}
	for i := len(r) - 2; i >= 0; i-- {
		if strings.ContainsRune(openers, r[i]) {
			base, sub := strings.TrimSpace(string(r[:i])), strings.TrimSpace(string(r[i+1:len(r)-1]))
			if base == "" || sub == "" {
				return "", false
			}
			return base, true
		}
	}
	return "", false
}

func songContainsHanLike(s string) bool {
	for _, r := range s {
		if songHanLike(r) {
			return true
		}
	}
	return false
}

// songLyricsShingles:这条写法正文的三元组与词元集合,第一次用到时才剥。正文不可信或太短时两个都是 nil。标了纯音乐的照样剥:
// 纯音乐标记在共享组里整组跟着标(18 章决策 32),要是因此不看正文,只靠歌词连着的一组标完就散了,撤标时也找不回组里别的写法。
// 一边标了、一边没标的那一对不拿歌词作证(lyricsEdges、songIndependentLyricsMatch)。
func (v *songVariant) lyricsShingles() (songHashSet, songHashSet) {
	if v.shinglesDone {
		return v.shingles, v.words
	}
	v.shinglesDone = true
	if !v.evTrusted {
		return nil, nil
	}
	tokens := songLyricsTokens(songLyricsBody(v.evLyrics.String()))
	if len(tokens) < songLyricsMinTokens {
		return nil, nil
	}
	v.shingles, v.words = songShingles(tokens), songWordSet(tokens)
	return v.shingles, v.words
}

// releaseLyricsEvidence 放掉从正文算出来的那几样(词元、三元组、时间轴),再要用时现算。全库各留一份是几十兆,
// 建表和报告之后没有哪一步常用它们。
func (v *songVariant) releaseLyricsEvidence() {
	v.shingles, v.words, v.shinglesDone = nil, nil, false
	v.timeline, v.timelineDone = nil, false
}

// displayedLines:这条写法显示的那条时间轴(displayedTimeline),第一次用到时才算。
func (v *songVariant) displayedLines() []timelineLine {
	if !v.timelineDone {
		v.timelineDone = true
		if v.evTrusted {
			v.timeline = displayedTimeline(v.evLyrics.String(), v.evYRC.String())
		}
	}
	return v.timeline
}

// vocalsKind:有没有人声。标了纯音乐、或歌名 / 专辑带伴奏类限定词的算没有;有可信的、带时间轴、够长的正文的算有。
// 两样都占时按没有算。存量写法没记是哪个播放器放的,「有自家歌词的播放器」这一路判不了。
func (v *songVariant) vocalsKind() songVocals {
	if v.vocalsDone {
		return v.vocals
	}
	v.vocalsDone = true
	switch {
	case v.instrumental || v.instrumentalVersion:
		v.vocals = songVocalsNone
	case v.audioLocale == "zxx":
		v.vocals, v.vocalsByLocale = songVocalsNone, true
	case v.audioLocale != "":
		v.vocals, v.vocalsByLocale = songVocalsPresent, true
	case len(v.displayedLines()) >= timelineOffsetMinMatched:
		if s, _ := v.lyricsShingles(); s != nil {
			v.vocals = songVocalsPresent
		}
	}
	return v.vocals
}

// loadDecisionTitles:从解析决策的候选里取网易云给这条写法的 id 登记的歌名(两槽里网易云候选只有一种歌名时才对得上号),
// 和当前歌词那个候选在源那边的歌名。QQ、Apple 的链接是另外单独查的,跟歌词候选对不上号,不取。dir 是旁路文件的目录,
// 空串时都当不知道。
func (v *songVariant) loadDecisionTitles(dir string) {
	if v.titlesDone {
		return
	}
	v.titlesDone = true
	if dir == "" {
		return
	}
	latest, applied := v.evidenceDecisions()
	if latest == nil && applied == nil {
		return
	}
	pool := readDecisionSidecar(filepath.Join(dir, decisionSidecarName(v.key))).slots()
	netease := map[string]bool{}
	for _, d := range []*lyricsDecision{latest, applied} {
		if det := resolveSlot(d, pool); det != nil {
			for _, c := range det.Candidates {
				if t := strings.TrimSpace(c.Title); c.Source == "netease" && t != "" {
					netease[t] = true
				}
			}
		}
	}
	if id := v.id(songIDNeteaseSong); id != "" && len(netease) == 1 {
		for t := range netease {
			v.registered = map[string]string{songIDNeteaseSong + ":" + id: t}
		}
	}
	if d := applied; d != nil && d.Winner != "" {
		if det := resolveSlot(d, pool); det != nil {
			for _, c := range det.Candidates {
				if c.Source == d.Winner {
					v.winnerTitle = strings.TrimSpace(c.Title)
					break
				}
			}
		}
	}
}

// songTitlesCompatible:平台登记的歌名跟写法歌名是不是同一首。同一种文字时按写法族键相等或互相包含;
// 文字不同(一边含汉字 / 假名、一边不含)时判不了,crossScript 为 true。
func songTitlesCompatible(registered, title string) (ok, crossScript bool) {
	a, b := songFamilyTitle(registered), songFamilyTitle(title)
	if a == "" || b == "" {
		return false, false
	}
	if songContainsHanLike(songCoreTitle(registered)) != songContainsHanLike(songCoreTitle(title)) {
		return false, true
	}
	return a == b || strings.Contains(a, b) || strings.Contains(b, a), false
}
