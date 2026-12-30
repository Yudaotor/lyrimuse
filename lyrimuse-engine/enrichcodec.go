package main

import (
	"encoding/binary"
	"encoding/json"
	"math"
	"math/bits"
	"strings"
	"sync"
	"sync/atomic"
)

// 主缓存条目在内存里的编码,见 15 章决策 231。只在本进程里用、不落盘,布局随便改。
//
// entryCoder 存和取走同一份字段清单(entryFields / decisionFields / …):每个字段一位「有没有值」,有值的才占地方。加字段只在清单里加一行,
// 存取的顺序天然一致。取出来的字符串直接指进那段编码,不另外分配,编码随之留在内存里;清单、表和判决每次取都是新的一份。
type entryCoder struct {
	storing bool
	part    entryPart          // 取:还原到哪一段为止
	words   [entryWords]uint64 // 当前这一层的「有没有值」
	bit     uint
	buf     []byte // 存:写到这里
	data    string // 取:从这里读
	pos     int
}

const entryWords = 4

var entryCoders = sync.Pool{New: func() any { return &entryCoder{storing: true} }}

// encodeEntry 把 e 除正文外的内容编成一段。
func encodeEntry(e *enrichEntry) string {
	c := entryCoders.Get().(*entryCoder)
	const room = 1 + 8*entryWords // 开头那几个字要等字段走完才知道,先空出来
	c.words, c.bit = [entryWords]uint64{}, 0
	c.buf = append(c.buf[:0], make([]byte, room)...)
	c.entryFields(e)
	var head [room]byte
	n := 1
	for i, w := range c.words {
		if w != 0 {
			head[0] |= 1 << i
			binary.LittleEndian.PutUint64(head[n:], w)
			n += 8
		}
	}
	copy(c.buf[room-n:], head[:n])
	data := string(c.buf[room-n:])
	if cap(c.buf) <= 64<<10 {
		entryCoders.Put(c)
	}
	return data
}

// entryPart 取一条时要还原多少。
type entryPart uint8

const (
	entryWhole     entryPart = iota
	entryNoVerdict           // 除了判决都要(enrichMap.lean)
	entryScalars             // 只要标量字段(enrichMap.brief)
)

var entryDecoders = sync.Pool{New: func() any { return new(entryCoder) }}

// decodeEntry 把 encodeEntry 的结果还原进 e(除正文外)。
func decodeEntry(data string, e *enrichEntry, part entryPart) {
	c := entryDecoders.Get().(*entryCoder)
	c.decode(data, e, part)
	c.data = ""
	entryDecoders.Put(c)
}

// decode 同 decodeEntry,c 是取用的那种(storing 为 false)。整趟遍历共用一个,不逐条分配。
func (c *entryCoder) decode(data string, e *enrichEntry, part entryPart) {
	if data == "" {
		return
	}
	c.data, c.pos, c.bit, c.part = data, 1, 0, part
	for i := range c.words {
		c.words[i] = 0
		if data[0]&(1<<i) != 0 {
			c.words[i] = c.word64()
		}
	}
	c.entryFields(e)
}

func (c *entryCoder) word64() uint64 {
	b := c.data[c.pos : c.pos+8]
	c.pos += 8
	return uint64(b[0]) | uint64(b[1])<<8 | uint64(b[2])<<16 | uint64(b[3])<<24 |
		uint64(b[4])<<32 | uint64(b[5])<<40 | uint64(b[6])<<48 | uint64(b[7])<<56
}

// has 轮到下一个字段:存的时候记下有没有值,取的时候答有没有值。
func (c *entryCoder) has(set bool) bool {
	w, m := c.bit/64, uint64(1)<<(c.bit%64)
	c.bit++
	if !c.storing {
		return c.words[w]&m != 0
	}
	if set {
		c.words[w] |= m
	}
	return set
}

// section 从第 i 个字开始往下排;前面的字排满了溢过来就是清单分组分错了。
func (c *entryCoder) section(i uint) {
	if c.bit > i*64 {
		panic("entryCoder: section overflow")
	}
	c.bit = i * 64
}

func (c *entryCoder) uint(v uint64) uint64 {
	if c.storing {
		c.buf = binary.AppendUvarint(c.buf, v)
		return v
	}
	var x uint64
	for s := uint(0); ; s += 7 {
		b := c.data[c.pos]
		c.pos++
		x |= uint64(b&0x7f) << s
		if b < 0x80 {
			return x
		}
	}
}

func (c *entryCoder) text(s string) string {
	n := int(c.uint(uint64(len(s))))
	if c.storing {
		c.buf = append(c.buf, s...)
		return s
	}
	s = c.data[c.pos : c.pos+n]
	c.pos += n
	return s
}

func (c *entryCoder) str(p *string) {
	if c.has(*p != "") {
		*p = c.text(*p)
	}
}

// strOr:多半跟 ref 一样的字段,一样时只记一位。
func (c *entryCoder) strOr(p *string, ref string) {
	if c.has(*p != "" && *p == ref) {
		*p = ref
		c.bit++
		return
	}
	c.str(p)
}

func (c *entryCoder) flag(p *bool) { *p = c.has(*p) }

// entryInt 整数字段:有值才存,变长。
func entryInt[T int | int64 | uint32 | uint8](c *entryCoder, p *T) {
	if !c.has(*p != 0) {
		return
	}
	v := int64(*p)
	u := c.uint(uint64(v)<<1 ^ uint64(v>>63))
	*p = T(int64(u>>1) ^ -int64(u&1))
}

func (c *entryCoder) float(p *float64) {
	if c.has(math.Float64bits(*p) != 0) {
		*p = math.Float64frombits(bits.ReverseBytes64(c.uint(bits.ReverseBytes64(math.Float64bits(*p)))))
	}
}

// entryNames 取值就那么几十种的短串(源名、语言、路径……)编成号。只增不减,满了的照原文存。
var entryNames struct {
	mu   sync.Mutex
	ids  sync.Map // string → uint32,从 1 起
	n    atomic.Uint32
	text [2048]string // 写好一格才发出它的号,所以读不用锁
}

const entryNameMax = 40

func entryNameID(s string) uint32 {
	if id, ok := entryNames.ids.Load(s); ok {
		return id.(uint32)
	}
	if len(s) > entryNameMax {
		return 0
	}
	entryNames.mu.Lock()
	defer entryNames.mu.Unlock()
	if id, ok := entryNames.ids.Load(s); ok {
		return id.(uint32)
	}
	n := entryNames.n.Load()
	if int(n) >= len(entryNames.text) {
		return 0
	}
	s = strings.Clone(s)
	entryNames.text[n] = s
	entryNames.n.Store(n + 1)
	entryNames.ids.Store(s, n+1)
	return n + 1
}

func (c *entryCoder) nameText(s string) string {
	if c.storing {
		id := entryNameID(s)
		c.uint(uint64(id))
		if id == 0 {
			c.text(s)
		}
		return s
	}
	if id := c.uint(0); id != 0 {
		return entryNames.text[id-1]
	}
	return c.text("")
}

func (c *entryCoder) name(p *string) {
	if c.has(*p != "") {
		*p = c.nameText(*p)
	}
}

// entryList 清单:nil 和空清单分得开。each 存取一项。
func entryList[T any](c *entryCoder, p *[]T, each func(*entryCoder, *T)) {
	if !c.has(*p != nil) {
		return
	}
	n := int(c.uint(uint64(len(*p))))
	if !c.storing {
		*p = make([]T, n)
	}
	for i := range *p {
		each(c, &(*p)[i])
	}
}

func (c *entryCoder) strs(p *[]string) {
	entryList(c, p, func(c *entryCoder, s *string) { *s = c.text(*s) })
}

func (c *entryCoder) names(p *[]string) {
	if c.has(*p != nil) {
		c.nameItems(p)
	}
}

func (c *entryCoder) nameItems(p *[]string) {
	n := int(c.uint(uint64(len(*p))))
	if !c.storing {
		*p = make([]string, n)
	}
	for i := range *p {
		(*p)[i] = c.nameText((*p)[i])
	}
}

// sharedNames 整份就那么几十种的短串清单(开着哪些源、跳过哪些源):同样的一份只留一个,取出来大家共用、不分配。谁都不许就地改
// 取出来的清单(append 会另起一份,不碍事)。
func (c *entryCoder) sharedNames(p *[]string) {
	if !c.has(*p != nil) {
		return
	}
	var id uint32
	if c.storing {
		id = entryNameListID(*p)
	}
	id = uint32(c.uint(uint64(id)))
	switch {
	case id == 0:
		c.nameItems(p)
	case !c.storing:
		*p = entryNameLists.lists[id-1]
	}
}

// entryNameLists 整份的短串清单编成号,规矩同 entryNames。
var entryNameLists struct {
	mu    sync.Mutex
	ids   map[string]uint32 // 各项用 \x00 接起来 → 号,从 1 起
	lists [1024][]string
}

const entryNameListMaxItems = 32

func entryNameListID(list []string) uint32 {
	if len(list) > entryNameListMaxItems {
		return 0
	}
	var room [512]byte
	key := room[:0]
	for _, s := range list {
		if len(s) > entryNameMax || strings.IndexByte(s, 0) >= 0 {
			return 0
		}
		key = append(append(key, s...), 0)
	}
	entryNameLists.mu.Lock()
	defer entryNameLists.mu.Unlock()
	if id := entryNameLists.ids[string(key)]; id != 0 {
		return id
	}
	n := len(entryNameLists.ids)
	if n >= len(entryNameLists.lists) {
		return 0
	}
	own := make([]string, len(list))
	for i, s := range list {
		if id := entryNameID(s); id != 0 {
			own[i] = entryNames.text[id-1]
		} else {
			own[i] = strings.Clone(s)
		}
	}
	entryNameLists.lists[n] = own
	if entryNameLists.ids == nil {
		entryNameLists.ids = map[string]uint32{}
	}
	entryNameLists.ids[string(key)] = uint32(n + 1)
	return uint32(n + 1)
}

// entryMap 表:nil 和空表分得开。each 存取一个值。
func entryMap[V any](c *entryCoder, p *map[string]V, each func(*entryCoder, *V)) {
	if !c.has(*p != nil) {
		return
	}
	n := int(c.uint(uint64(len(*p))))
	if c.storing {
		for k, v := range *p {
			c.text(k)
			each(c, &v)
		}
		return
	}
	m := make(map[string]V, n)
	for range n {
		k := c.text("")
		var v V
		each(c, &v)
		m[k] = v
	}
	*p = m
}

func (c *entryCoder) strMap(p *map[string]string) {
	entryMap(c, p, func(c *entryCoder, s *string) { *s = c.text(*s) })
}

// nested 一个套在里面的结构,字段(最多 32 个)的「有没有值」单独记四个字节。
func (c *entryCoder) nested(fields func()) {
	words, bit := c.words, c.bit
	c.words, c.bit = [entryWords]uint64{}, 0
	if c.storing {
		at := len(c.buf)
		c.buf = append(c.buf, 0, 0, 0, 0)
		fields()
		binary.LittleEndian.PutUint32(c.buf[at:], uint32(c.words[0]))
	} else {
		b := c.data[c.pos : c.pos+4]
		c.pos += 4
		c.words[0] = uint64(b[0]) | uint64(b[1])<<8 | uint64(b[2])<<16 | uint64(b[3])<<24
		fields()
	}
	if c.bit > 32 {
		panic("entryCoder: too many fields in a nested record")
	}
	c.words, c.bit = words, bit
}

// entryFields 条目的字段清单。正文(bodyText)不在这里:它们在 packedEntry 里单放。标量在前(常用的一组,多半整组为空的两组),
// 清单和表其次,判决最后:brief、lean 读到自己要的那一段末尾就停,后面的一个字节都不看。
func (c *entryCoder) entryFields(e *enrichEntry) {
	c.str(&e.CoverURL)
	c.str(&e.AccentColor)
	c.str(&e.NeteaseURL)
	c.str(&e.AppleURL)
	c.str(&e.QQURL)
	c.str(&e.QQAlbumMid)
	c.str(&e.QQSingerMid)
	c.str(&e.SpotifyURL)
	c.str(&e.CoverAlbum)
	c.str(&e.Song)
	c.str(&e.ISRCLookup)
	c.name(&e.CoverSource)
	c.name(&e.LyricsSource)
	c.name(&e.LyricsOrigin)
	c.name(&e.SongLanguage)
	c.strOr(&e.MotionCoverFor, e.CoverURL)
	c.strOr(&e.CoverSettled, e.CoverURL)
	c.flag(&e.MotionCoverChecked)
	c.flag(&e.Instrumental)
	entryInt(c, &e.BodyCRC)
	entryInt(c, &e.BodyFields)
	entryInt(c, &e.LyricsBGChecked)
	entryInt(c, &e.LyricsScore)
	entryInt(c, &e.LyricsScoringVersion)
	entryInt(c, &e.LyricsScoringRevision)
	entryInt(c, &e.TS)
	c.float(&e.ResolvedDurationSecs)
	c.float(&e.DurationSecs)
	entryInt(c, &e.LyricsKanaChecked)
	entryInt(c, &e.LyricsRomaExportRules)
	entryInt(c, &e.LyricsRetryTS)
	entryInt(c, &e.LyricsRetryCount)
	entryInt(c, &e.LyricsFillTS)
	entryInt(c, &e.LyricsFillCount)
	entryInt(c, &e.PeripheralRetryCount)
	entryInt(c, &e.PeripheralTS)
	entryInt(c, &e.CoverUpgradeCheckTS)
	entryInt(c, &e.CoverUpgradeCheckRules)
	entryInt(c, &e.CoverMissingRetryRules)
	entryInt(c, &e.CoverAppleAlbumCheckTS)
	entryInt(c, &e.CoverSettleCheckTS)
	c.strOr(&e.CoverSettleCheckFor, e.CoverURL)
	c.strOr(&e.PublicCoverFor, e.CoverURL)
	c.str(&e.PublicCoverURL)
	if c.section(1); c.storing || c.words[1] != 0 {
		c.entryMore(e)
	}
	if c.section(2); c.storing || c.words[2] != 0 {
		c.entryRare(e)
	}
	if c.section(3); !c.storing && (c.part == entryScalars || c.words[3] == 0) {
		return
	}
	c.entryLists(e)
	if c.storing || c.part == entryWhole {
		c.decisionSlots(e)
	}
}

// entryMore 从第 64 位起:少数条目才有的标量。
func (c *entryCoder) entryMore(e *enrichEntry) {
	c.str(&e.MotionCoverURL)
	c.str(&e.MotionPreviewURL)
	c.name(&e.MotionCoverSources)
	c.flag(&e.MotionCoverIdentityVerified)
	entryInt(c, &e.LyricsRescoreCount)
	entryInt(c, &e.LyricsRescoreTS)
	entryInt(c, &e.LyricsRescoreVersion)
	entryInt(c, &e.LyricsRescoreRevision)
	c.str(&e.LyricsKana)
	c.str(&e.LyricsKanaRomaFor)
	c.str(&e.LyricsWordLookup)
	c.str(&e.LyricsKanaUser)
	c.str(&e.LyricsRomaUser)
	if c.has(e.LyricsRomaExport != nil) {
		if !c.storing {
			e.LyricsRomaExport = new(string)
		}
		*e.LyricsRomaExport = c.text(*e.LyricsRomaExport)
	}
	entryInt(c, &e.LyricsRomaExportSrc)
	entryInt(c, &e.InstrumentalRecheckCount)
	c.flag(&e.PeripheralPending)
	c.name(&e.LyricsTrLang)
	c.name(&e.LyricsTrSource)
	entryInt(c, &e.TranslationRetryCount)
	entryInt(c, &e.TranslationTS)
	c.name(&e.TranslationLang)
	c.flag(&e.PlayerSpoken)
	c.str(&e.SpotifyTrackID)
	c.str(&e.SpotifyCanvasURL)
	c.str(&e.SpotifyAlbumID)
	c.str(&e.SpotifyArtistID)
	c.str(&e.KKBOXURL)
	c.str(&e.KKBOXAlbumID)
	c.str(&e.KKBOXArtistID)
	c.str(&e.AmazonURL)
	c.str(&e.AmazonAlbumASIN)
	c.str(&e.AmazonArtistASIN)
	c.str(&e.SodaURL)
	c.str(&e.SodaAlbumID)
	c.str(&e.SodaArtistID)
	c.str(&e.KugouURL)
	c.str(&e.KuwoURL)
	c.str(&e.StreetVoiceURL)
	c.str(&e.VideoFrameURL)
	c.str(&e.YouTubeMusicURL)
	c.str(&e.YouTubeMusicAlbum)
	c.name(&e.YouTubeMusicAlbumLang)
	entryInt(c, &e.YouTubeMusicAlbumRev)
	c.str(&e.YouTubeMusicAlbumID)
	c.str(&e.YouTubeMusicArtistID)
	c.str(&e.LyricsNativeVideoID)
	c.flag(&e.YouTubeMusicLinkOnly)
	c.flag(&e.YouTubeMusicMV)
}

// entryRare 从第 128 位起:几乎没有条目用到的标量。
func (c *entryCoder) entryRare(e *enrichEntry) {
	c.name(&e.PlainLyricsSource)
	for _, r := range [2]*lyricsCreditRecord{&e.PlainLyricsCredit, &e.LyricsCredit} {
		if c.has(*r != lyricsCreditRecord{}) {
			c.creditFields(r)
		}
	}
	if r := &e.LyricsRefetch; c.has(*r != lyricsRefetchRecord{}) {
		c.nested(func() {
			c.name(&r.Source)
			c.str(&r.Item)
			entryInt(c, &r.Revision)
		})
	}
	c.str(&e.LyricsListedAlbum)
	c.str(&e.LyricsSearchTitle)
	c.str(&e.NeteaseRejected)
	c.str(&e.CanonicalArtist)
	c.name(&e.CanonicalArtistSource)
	c.str(&e.InferredArtist)
	c.str(&e.InferredAlbum)
	c.str(&e.LyricsSourceURL)
	c.str(&e.LyricsSourceChoice)
	c.str(&e.ManualPickSHA)
	c.str(&e.LyricsConfirmedSHA)
	entryInt(c, &e.SongShare)
	c.str(&e.LyricsEntityOrigin)
	c.flag(&e.ManualLyrics)
	c.flag(&e.InstrumentalCleared)
	c.flag(&e.InstrumentalOneSource)
	c.flag(&e.LyricsDecisionAppliedSame)
}

// entryLists 从第 192 位起:清单和表,后面接着判决。
func (c *entryCoder) entryLists(e *enrichEntry) {
	c.strs(&e.LyricsSongwriters)
	c.names(&e.LyricsSourcesSeen)
	c.names(&e.LyricsSourcesResponded)
	c.sharedNames(&e.LyricsSourcesEnabled)
	c.sharedNames(&e.LyricsSourcesSkipped)
	c.strs(&e.ISRCs)
	entryMap(c, &e.ISRCLevels, func(c *entryCoder, s *string) { *s = c.nameText(*s) })
	c.strs(&e.Players)
	c.strMap(&e.PlayerSongIDs)
	c.strMap(&e.PlayerAlbumIDs)
	c.strMap(&e.PlayerCovers)
	entryMap(c, &e.Reported, (*entryCoder).reportedFields)
	entryMap(c, &e.PlayerLyrics, (*entryCoder).playerLyricsFields)
	entryMap(c, &e.LyricsPluginMajors, func(c *entryCoder, n *int) {
		c.nested(func() { entryInt(c, n) })
	})
	entryMap(c, &e.LyricsTrShelf, (*entryCoder).shelfFields)
	entryMap(c, &e.Unknown, func(c *entryCoder, raw *json.RawMessage) {
		c.nested(func() {
			if c.has(*raw != nil) {
				*raw = json.RawMessage(c.text(string(*raw)))
			}
		})
	})
}

func (c *entryCoder) reportedFields(r *reportedName) {
	c.nested(func() {
		c.str(&r.Title)
		c.str(&r.Artist)
		c.str(&r.Album)
	})
}

func (c *entryCoder) playerLyricsFields(p *playerLyricsAlt) {
	c.nested(func() {
		c.str(&p.MainFP)
		c.name(&p.Source)
		c.str(&p.Lyrics)
		c.str(&p.YRC)
		c.str(&p.Tr)
		c.name(&p.TrLang)
		c.str(&p.BG)
		entryInt(c, &p.ShiftMs)
		entryInt(c, &p.At)
		c.name(&p.Origin)
		if c.has(p.Credit != lyricsCreditRecord{}) {
			c.creditFields(&p.Credit)
		}
	})
}

func (c *entryCoder) shelfFields(s *shelvedTranslation) {
	c.nested(func() {
		c.str(&s.Tr)
		entryInt(c, &s.LyricsCRC)
		c.flag(&s.NotMachine)
		c.name(&s.Source)
	})
}

func (c *entryCoder) creditFields(r *lyricsCreditRecord) {
	c.nested(func() {
		c.name(&r.By)
		c.str(&r.Page)
		c.str(&r.Submitter)
		c.str(&r.SubmitterID)
		entryInt(c, &r.ID)
		c.str(&r.Query)
		c.str(&r.ETag)
		entryInt(c, &r.CheckedAt)
	})
}

// decisionSlots 两槽判决。多数条目两槽是同一个对象,只存一份,取出来还是同一个对象。
func (c *entryCoder) decisionSlots(e *enrichEntry) {
	if c.has(e.LyricsDecision != nil) {
		e.LyricsDecision = c.decisionFields(e.LyricsDecision)
	}
	if c.has(e.LyricsDecisionApplied != nil && e.LyricsDecisionApplied == e.LyricsDecision) {
		e.LyricsDecisionApplied = e.LyricsDecision
		c.bit++
	} else if c.has(e.LyricsDecisionApplied != nil) {
		e.LyricsDecisionApplied = c.decisionFields(e.LyricsDecisionApplied)
	}
}

func (c *entryCoder) decisionFields(d *lyricsDecision) *lyricsDecision {
	if !c.storing {
		d = new(lyricsDecision)
	}
	c.nested(func() {
		c.name(&d.Path)
		entryInt(c, &d.DecidedAt)
		entryInt(c, &d.ScoringVersion)
		entryInt(c, &d.ScoringRevision)
		c.str(&d.entryKey)
		c.str(&d.QueryArtist)
		c.str(&d.QueryTitle)
		c.str(&d.QueryAlbum)
		c.float(&d.DurationSecs)
		c.names(&d.SourcesResponded)
		if c.has(d.SourcesReached != nil) {
			c.reachedFields(&d.SourcesReached)
		}
		c.names(&d.SourcesEmpty)
		c.names(&d.SourcesUnanswered)
		c.sharedNames(&d.SourcesSkipped)
		c.strMap(&d.statsSkips)
		c.names(&d.statsAsked)
		c.flag(&d.skipStats)
		c.name(&d.Winner)
		c.flag(&d.Applied)
		entryList(c, &d.Candidates, (*entryCoder).candidateFields)
		c.name(&d.RetryMethod)
		c.str(&d.CorrectedTitle)
		entryList(c, &d.QueriesTried, (*entryCoder).queryFields)
		c.names(&d.BorrowsOff)
		c.str(&d.ReusedFrom)
		c.str(&d.WinnerArtist)
		c.float(&d.SongDurationSecs)
		c.flag(&d.DetailsExternal)
	})
	return d
}

func (c *entryCoder) reachedFields(p **bool) {
	var v uint64
	if c.storing && **p {
		v = 1
	}
	if yes := c.uint(v) == 1; !c.storing {
		*p = &yes
	}
}

func (c *entryCoder) candidateFields(d *lyricsDecisionCandidate) {
	c.nested(func() {
		c.name(&d.Source)
		entryInt(c, &d.Score)
		entryList(c, &d.ScoreTerms, (*entryCoder).scoreTermFields)
		c.str(&d.Title)
		c.str(&d.Artist)
		c.str(&d.Album)
		c.str(&d.CoverURL)
		c.float(&d.SourceReportedDurationSecs)
		c.flag(&d.HasWordTiming)
		c.flag(&d.Instrumental)
		c.flag(&d.TrackFoundNoLyrics)
		c.flag(&d.PlayerInstrumental)
		entryInt(c, &d.BakedTranslationLines)
		c.names(&d.ConsensusPeers)
		c.str(&d.MachineWitness)
	})
}

func (c *entryCoder) scoreTermFields(t *scoreTerm) {
	c.nested(func() {
		c.name(&t.Kind)
		entryInt(c, &t.Points)
	})
}

func (c *entryCoder) queryFields(q *lyricQueryRecord) {
	c.nested(func() {
		c.str(&q.Artist)
		c.str(&q.Title)
		c.name(&q.Reason)
		c.name(&q.Origin)
		c.names(&q.Sources)
	})
}
