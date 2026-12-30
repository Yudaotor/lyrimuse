package main

import (
	"fmt"
	"hash/crc32"
	"hash/maphash"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"
)

// lyricsDirValue 是歌词文件夹的当前位置,读写都经 lyricsDir() / setLyricsDir()。空 = 不导出
// (还没初始化、或路径解析失败)。常驻进程里它会被热切换(见 lyricsdirswitch.go),读取方在一次
// 操作里要用同一个目录时先取一份局部变量,别在循环里反复调 lyricsDir()。
var lyricsDirValue atomic.Pointer[string]

func lyricsDir() string {
	if p := lyricsDirValue.Load(); p != nil {
		return *p
	}
	return ""
}

func setLyricsDir(dir string) { lyricsDirValue.Store(&dir) }

// splitEnrichKey 拆 "artist|title|album" cache key,只按前两个 "|" 分(专辑名里偶尔
// 出现的 "|" 不会把切分打乱),跟 Swift 侧 EnrichCacheStore.splitKey(desktop-lyrics)
// 逐字对应。
func splitEnrichKey(key string) (artist, title, album string) {
	parts := strings.SplitN(key, "|", 3)
	if len(parts) < 3 {
		return "", "", ""
	}
	return parts[0], parts[1], parts[2]
}

// lyricsFileHeader 拼出 .lrc/.yrc 文件顶部统一的头部标签块。
//
// sanitizeLyricsFilename 是单向有损转换,不能从文件名反推出原始的 artist|title|album,
// 所以文件对应哪首歌必须能从文件内容本身准确还原。这里用真实(未转义)的歌手/歌名/专辑
// 名写标准 LRC 的 [ar:]/[ti:]/[al:] 标签,顺带也是任何 .lrc 工具都认识的写法。
// source/manual 是非标准但无害的自定义标签,Swift 的 LRCParser/YRCParser 只认时间戳
// 格式的行,匹配不上会直接跳过,不需要改任何解析器。
// credit 是要注明出处的歌词多出来的两行(lyricsCreditRecord.fileHeader)。
func lyricsFileHeader(artist, title, album, source string, manual bool, credit lyricsCreditRecord) string {
	var b strings.Builder
	fmt.Fprintf(&b, "[ar:%s]\n[ti:%s]\n[al:%s]\n", artist, title, album)
	if source != "" {
		fmt.Fprintf(&b, "[source:%s]\n", source)
	}
	if manual {
		b.WriteString("[manual:1]\n")
	}
	b.WriteString(credit.fileHeader())
	b.WriteString("\n")
	return b.String()
}

// lyricsFileSuffixes 是逐行、译文、音译、逐字四格各自的后缀,顺序跟 enrichEntry 里
// 歌词家族字段的语义一一对应。逐字那一格实际写成哪几种格式由设置定(lyricswordformat.go),
// 歌词文件夹里会出现的全部后缀见 lyricsAllFileSuffixes。
var lyricsFileSuffixes = [4]string{".lrc", ".tr.lrc", ".roma.lrc", ".yrc"}

// exportLyricsFiles writes/updates the standalone lyrics-family file group
// (<base>.lrc/.tr.lrc/.roma.lrc 和设置里选的逐字格式,只在对应字段非空时才写)per entry that
// currently has lyrics, one level outside enrichCache. Full sweep over
// enrichCache every call.
//
// 是"歌词部分以 lyrics/ 文件夹为权威源"里 Go 侧的主写入路径(配合 importLyricsFromFiles
// 做启动时的调和)。对每个 key 的每个可能后缀都显式做"该有就写、不该有就删"——比如某
// 条目的逐字时间轴被 removeWordTiming 清空了,这里要把之前导出的逐字文件一并删掉,
// 否则下次启动 importLyricsFromFiles 会把这个残留文件当成"文件夹里有数据"重新读回来,
// 悄悄撤销刚做的"移除逐字时间轴"操作。
//
// 整条目删除的清理走 Swift 侧(desktop-lyrics 的"歌词管理"窗口删除时会同时删文件),
// 这里的 Go-side sweep 无法区分"这个 key 刚被显式删除"和"这个 key 从未存在过",所以
// 只负责清理仍存在条目的*过期变体文件*(如上)。
//
// 全量导出在常驻进程里只读比记录对不上的文件(见 lyricsfilestate.go),没有记录时(CLI、单测)每个条目逐个读比
// 它的每个文件,条目上千时是秒级的磁盘 IO;运行期只改了个别条目的路径用 exportLyricsFilesFor。
func exportLyricsFiles() {
	exportLyricsFilesMatching(nil)
}

// exportLyricsFilesFor 只导出 keys 以及跟它们落在同一个文件名(大小写折叠后)的条目,对这些
// 条目写出的文件与全量导出逐字节相同。碰撞组必须整组导出:新条目让组从 1 个变成 2 个时,
// 原来那个条目要改用带哈希后缀的文件名、并删掉它原先的无后缀文件。
func exportLyricsFilesFor(keys ...string) {
	if len(keys) == 0 {
		return
	}
	folds := make(map[uint64]bool, len(keys))
	for _, k := range keys {
		folds[lyricsFileFold(k)] = true
	}
	exportLyricsFilesMatching(folds)
	// 这几条的正文或读音可能刚换过:按屏上规则核一遍导出读音,变了会再导出这几条(exportroma.go)。
	requestExportRoma(keys...)
}

// lyricsDisambiguatedBase 碰撞组里这个 key 用的文件名(不含后缀):确定性哈希后缀,见下面碰撞消歧那段。
func lyricsDisambiguatedBase(key string) string {
	sum := crc32.ChecksumIEEE([]byte(key))
	return fmt.Sprintf("%s~%06x", sanitizeLyricsFilename(key), sum&0xFFFFFF)
}

// lyricsFileFold 是"文件系统会认成同一份文件"的分组键(折叠后文件名的摘要,只在本进程里比),见下面碰撞消歧那段。只取决于 key,按 key 记住:每次提交歌词
// (exportLyricsFilesFor)都要给整个缓存的 key 各算一遍。条目数超过 lyricsFoldMemoMax 整张清掉重来。
const lyricsFoldMemoMax = 64 << 10

var (
	lyricsFoldMemoMu sync.RWMutex
	lyricsFoldMemo   = map[uint64]uint64{} // 键是 key 的摘要
	lyricsFoldSeed   = maphash.MakeSeed()
)

func lyricsFileFold(key string) uint64 {
	k := maphash.String(lyricsFoldSeed, key)
	lyricsFoldMemoMu.RLock()
	v, ok := lyricsFoldMemo[k]
	lyricsFoldMemoMu.RUnlock()
	if ok {
		return v
	}
	v = maphash.String(lyricsFoldSeed, strings.ToLower(sanitizeLyricsFilename(key)))
	lyricsFoldMemoMu.Lock()
	if len(lyricsFoldMemo) >= lyricsFoldMemoMax {
		lyricsFoldMemo = map[uint64]uint64{}
	}
	lyricsFoldMemo[k] = v
	lyricsFoldMemoMu.Unlock()
	return v
}

// lyricsExportMu:导出从取快照到写完整段串行。同一首几乎同时导两次(换词那次和机翻回填那次)时,先取到旧快照的那次可能
// 后写完、把新词盖回旧词;运行期写下的文件状态只在内存里,下次启动导入会认定文件被改过,把缓存改回旧词。
var lyricsExportMu sync.Mutex

// exportLyricsFilesMatching:onlyFolds 为 nil 时导出全部条目,否则只对分组键在其中的条目读写文件。
// 碰撞分组始终按全部条目计算。
func exportLyricsFilesMatching(onlyFolds map[uint64]bool) {
	lyricsExportMu.Lock()
	defer lyricsExportMu.Unlock()
	dir := lyricsDir()
	if dir == "" {
		return
	}
	type entryJob struct {
		key                  string
		artist, title, album string
		source               string
		manual               bool
		credit               lyricsCreditRecord
		bodies               [4]bodyText // 对应 lyricsFileSuffixes
		bg                   bodyText
		// roma:存着的导出读音(storedExportRoma),.roma.lrc 和 TTML 里的读音都用它;nil = 照原样导出。
		roma *string
		// pieces:四种变体内容的校验值和长度,长度 0 表示这个变体没有内容。文件要不要重写只看它,正文没读出来也判得了。
		pieces       [4]crcPiece
		durationSecs float64
		trLang       string
		header, base string
		// disambiguated:base 加了哈希后缀(碰撞组)。src:背景人声接回正文那份 .lrc 的指纹(parenBGFileSource),不用接回时为 0。
		disambiguated bool
		src           uint32
		// loaded 为 true 之后 variants / cached / bgText 才有内容。cached 是缓存里原样的正文 / 逐字和导出用的读音,
		// 背景人声接回去之后跟 variants 不同(parenBGFileForm)。
		loaded           bool
		variants, cached [4]string
		bgText           string
	}
	// 只导出几个分组时,不在 onlyFolds 里的条目连拷都不拷:碰撞分组只对要导出的分组有意义,而同一分组的 key 分组键相同、
	// 必然都在 onlyFolds 里,整组照样算全。只遍历 key,条目约 1.4 KB,按值遍历会把整个缓存拷一遍。见 15 章决策 53。
	enrichMu.Lock()
	capHint := enrichCache.size()
	if onlyFolds != nil {
		capHint = len(onlyFolds)
	}
	jobs := make([]entryJob, 0, capHint)
	for key := range enrichCache.keys() {
		if onlyFolds != nil && !onlyFolds[lyricsFileFold(key)] {
			continue
		}
		e := enrichCache.at(key)
		if e.Lyrics.IsZero() {
			continue
		}
		artist, title, album := splitEnrichKey(key)
		if title == "" {
			// 没有歌名的残缺 key 不导出,免得被导入当成合法数据循环放大(见 lyricsimport.go 的 parseLyricsBytes)。
			// 没有歌手的照常导出:播放器不报歌手的歌(界面上的歌手是推断出来的,见 03 章决策 32)就是这种 key,
			// 不导出的话它的歌词(连同手改)只在缓存里,歌词备份和「清空 → 恢复」都带不上(11 章决策 138)。
			continue
		}
		j := entryJob{
			key: key, artist: artist, title: title, album: album,
			source: e.LyricsSource, manual: e.ManualLyrics, credit: e.LyricsCredit,
			bodies: [4]bodyText{e.Lyrics, e.LyricsTr, e.LyricsRoma, e.LyricsYRC}, bg: e.LyricsBG,
			roma: storedExportRoma(key, &e), durationSecs: e.DurationSecs, trLang: e.LyricsTrLang,
		}
		for v, t := range j.bodies {
			j.pieces[v] = t.piece()
		}
		if j.roma != nil {
			j.pieces[2] = crcPieceOf(*j.roma)
		}
		jobs = append(jobs, j)
	}
	enrichMu.Unlock()
	if len(jobs) == 0 {
		return
	}
	// loadJob 把这一条的正文读出来(可能退回在小文件里,不能持着 enrichMu 调)。
	loadJob := func(j *entryJob) bool {
		if j.loaded {
			return true
		}
		for v, t := range j.bodies {
			if v == 2 && j.roma != nil {
				j.variants[v] = *j.roma
				continue
			}
			s, err := t.load()
			if err != nil {
				return false
			}
			j.variants[v] = s
		}
		bg, err := j.bg.load()
		if err != nil {
			return false
		}
		j.cached, j.bgText, j.loaded = j.variants, bg, true
		return true
	}
	wordSourceOf := func(j *entryJob) lyricsWordSourceParts {
		return lyricsWordSourceParts{source: j.source, trLang: j.trLang, durationSecs: j.durationSecs,
			lrc: j.pieces[0], tr: j.pieces[1], roma: j.pieces[2], yrc: j.pieces[3], bg: j.bg.piece()}
	}
	// wordInputOf:写逐字文件要用的缓存内容(yrc 留空,由调用方填括号背景人声接回之后的那份)。
	wordInputOf := func(j *entryJob) lyricsWordFileInput {
		return lyricsWordFileInput{artist: j.artist, title: j.title, album: j.album, source: j.source, manual: j.manual, credit: j.credit,
			nativeYRC: j.cached[3], bg: j.bgText, durationSecs: j.durationSecs,
			lrc: j.cached[0], tr: j.cached[1], roma: j.cached[2], trLang: j.trLang}
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		noteFileErr("mkdir", dir, err)
		return
	}
	// 上次之后没人动过、要写的内容也没变的文件不读不写(见 lyricsfilestate.go)。全量导出先把目录列一遍,
	// 「在不在、动没动」都从这份列表里查,不再对每个可能的文件名逐个 stat / 删除;单首导出只碰那几个文件,直接 stat。
	useState := lyricsFileStateEnabled(dir)
	wordFormats := lyricsWordFormatsInUse()
	var present map[string]fs.FileInfo
	if onlyFolds == nil {
		present = listLyricsDir(dir)
	}
	statOf := func(name string) fs.FileInfo {
		if present != nil {
			return present[name]
		}
		info, err := os.Lstat(filepath.Join(dir, name))
		if err != nil {
			return nil
		}
		return info
	}
	remove := func(name string) {
		var info fs.FileInfo
		if present != nil {
			p, ok := present[name]
			if !ok {
				return
			}
			info = p
			delete(present, name)
		}
		path := filepath.Join(dir, name)
		// 状态记录里有、之后没动过的就是这边写出的那份,不用读出来认头部(换逐字格式时整库的旧格式文件都要删,一份份解开太慢)。
		if useState && info != nil {
			if _, same := lyricsFileUnchanged(dir, name, info); same {
				_ = os.Remove(path)
				forgetLyricsFile(dir, name)
				return
			}
		}
		// 认不出头部的文件(用户手改坏了、别的程序写的同名文件)不是这边导出的那份,不直接删:挪进废纸篓。
		if data, err := os.ReadFile(path); err == nil && !lyricsFileRecognized(name, data) {
			trashFile(path)
		} else {
			_ = os.Remove(path) // 忽略"文件本来就不存在"的错误,这是预期情况
		}
		forgetLyricsFile(dir, name)
	}

	// macOS 默认文件系统(APFS)大小写不敏感、只保留显示大小写——而这个项目本来就有个
	// 已知问题:media-control 偶尔读到的专辑名大小写跟 Music.app 真实库 tag 不一致,
	// 同一首歌因此长出两条大小写不同的缓存条目。这类 key 各自 sanitizeLyricsFilename
	// 出来的文件名只有大小写不同,在这台文件系统上其实是同一个文件,先写的会被后写的
	// 悄悄覆盖,是真实的数据丢失。所以按"文件系统实际会认成同一份文件"的键
	// (sanitizeLyricsFilename 结果统一转小写)分组,组内 ≥2 个不同 key 撞车的,给
	// 全部 key(不只是从第二个开始)都加一个确定性哈希后缀——用哈希而非遇到顺序决定,
	// 不受 Go map 遍历顺序(每次进程重启都随机)影响,同一个 key 每次都落在同一个文件名。
	perFold := make(map[uint64]int, len(jobs))
	for i := range jobs {
		perFold[lyricsFileFold(jobs[i].key)]++
	}
	for i := range jobs {
		j := &jobs[i]
		if perFold[lyricsFileFold(j.key)] > 1 {
			j.base, j.disambiguated = lyricsDisambiguatedBase(j.key), true
		} else {
			j.base = sanitizeLyricsFilename(j.key)
		}
		j.header = lyricsFileHeader(j.artist, j.title, j.album, j.source, j.manual, j.credit)
		// 括号里拆出来的背景人声接回正文 / 逐字再写(parenBGFileForm)。算一遍要把整首再拆一次核对,只在文件得重新比对时算:
		// 文件没动过、记录里的缓存原文指纹也一样就跳过。
		j.src = parenBGFileSourceOf(j.header, j.source, j.pieces[0], j.pieces[3], j.bg.piece())
	}

	// lineCurrent / wordCurrent:盘上这份文件没动过,而且就是按现在的缓存内容写的。
	lineCurrent := func(j *entryJob, k int, name string, info fs.FileInfo) bool {
		if !useState || info == nil {
			return false
		}
		if k == 0 && j.src != 0 {
			return lyricsFileUnchangedFrom(dir, name, info, j.src)
		}
		var sum crcSeq
		sum.str(j.header)
		sum.add(j.pieces[k])
		recorded, unchanged := lyricsFileUnchanged(dir, name, info)
		return unchanged && recorded == uint32(sum)
	}
	wordCurrent := func(name string, info fs.FileInfo, src uint32) bool {
		return useState && info != nil && lyricsFileUnchangedFrom(dir, name, info, src)
	}
	// 只有要重写的条目才读正文。读不回来的有一份就整轮不导出(少写一条会改变同名分组的命名、留下新旧混着的一组),下一次再来。
	for i := range jobs {
		j := &jobs[i]
		current := onlyFolds == nil
		for k, suffix := range lyricsFileSuffixes[:3] {
			current = current && (j.pieces[k].n == 0 || lineCurrent(j, k, j.base+suffix, statOf(j.base+suffix)))
		}
		if current && j.pieces[3].n > 0 {
			parts := wordSourceOf(j)
			for _, f := range wordFormats {
				name := j.base + f.suffix()
				current = current && wordCurrent(name, statOf(name), lyricsWordFileSourceOf(f, j.header, parts))
			}
		}
		if !current && !loadJob(j) {
			slog.Error("lyrics export: skipped this round, a lyrics body could not be read back", "key", j.key)
			return
		}
	}

	formsBefore, encodesBefore := parenBGFileForms.Load(), lyricsWordFileEncodes.Load()
	// 要重写的逐字文件先并行编好(换格式时整库都要重编,QRC 那层 3DES 一首几毫秒),下面的循环按顺序写。
	var preEncoded []lyricsWordPreEncoded
	// 换逐字格式那一趟在数进度(trackLyricsWordFormatSwitch):总数是有逐字的歌,编好、写出各记半首。
	progress := lyricsWordSwitchProgress.Load()
	if onlyFolds != nil {
		progress = nil
	}
	if progress != nil {
		withWords := 0
		for i := range jobs {
			if jobs[i].pieces[3].n > 0 {
				withWords++
			}
		}
		progress.total.Store(int64(withWords))
	}
	if onlyFolds == nil {
		preEncoded = preEncodeLyricsWordFiles(len(jobs), wordFormats, func(i int) (lyricsWordJob, bool) {
			j := &jobs[i]
			if j.pieces[3].n == 0 {
				return lyricsWordJob{}, false
			}
			if progress != nil {
				progress.encoded.Add(1)
			}
			if !j.loaded {
				return lyricsWordJob{}, false
			}
			return lyricsWordJob{base: j.base, header: j.header, in: wordInputOf(j), src: wordSourceOf(j)}, true
		}, func(name string, src uint32) bool { return wordCurrent(name, statOf(name), src) })
	}
nextJob:
	for i := range jobs {
		j := &jobs[i]
		if progress != nil && j.pieces[3].n > 0 {
			progress.written.Add(1)
		}
		base, header, src := j.base, j.header, j.src
		if !j.disambiguated {
			// 碰撞组缩回这一个 key 之后,它当初那份带哈希后缀的文件没人管了:导入按头部认身份,状态记录一失效
			// 就可能拿这份旧内容把新写的顶掉。名字是按这个 key 算的,确定是它自己的。
			hashed := lyricsDisambiguatedBase(j.key)
			for _, suffix := range lyricsAllFileSuffixes() {
				remove(hashed + suffix)
			}
		} else {
			// 这个 key 被判定需要消歧——顺手清掉它在"未加哈希后缀的原始文件名"下可能
			// 残留的旧文件:那个文件名现在同时"属于"碰撞组里好几个 key,内容早晚会被
			// 其中某一个的写入弄乱,留着只是一份意义不明的孤儿文件。
			plainBase := sanitizeLyricsFilename(j.key)
			for _, suffix := range lyricsAllFileSuffixes() {
				remove(plainBase + suffix)
			}
		}
		// 同理清掉"加长度上限之前那个更长的文件名"下的残留。这类文件是存量:长度上限
		// 是后加的,而在它之前、原子写(writeLyricsFileAtomic)之前,os.WriteFile 能把
		// 255 字节以内的长文件名直接写成功。留着它们不只是占地方——importLyricsFromFiles
		// 是按**文件头部标签**重建 key 的、不看文件名,所以这份旧内容下次启动会被当成
		// 用户文件读回来,把新写的那份顶掉。
		if untruncated := sanitizeLyricsFilenameUntruncated(j.key); untruncated != sanitizeLyricsFilename(j.key) {
			for _, suffix := range lyricsAllFileSuffixes() {
				// 名字本身超过 255 字节时 Remove 会返回 ENAMETOOLONG,那正说明它不可能
				// 存在过,和"文件不存在"一样忽略掉。
				remove(untruncated + suffix)
			}
		}
		formed := src == 0
		if preEncoded != nil && preEncoded[i].formed {
			j.variants[0], j.variants[3] = preEncoded[i].fileLRC, preEncoded[i].fileYRC
			formed = true
		}
		form := func() {
			if !formed {
				j.variants[0], j.variants[3] = parenBGFileForm(j.source, j.cached[0], j.cached[3], j.bgText)
				formed = true
			}
		}
		// put:把 full 写成 name。盘上那份内容一样(same)就只记状态;是背景人声接回去之前的写法、内容没别的变化(oldForm)时
		// 改写后修改时间留原样,歌词管理按更新时间排时不跳到最前;inherit 给出非零时间时改写后用它当修改时间(内容没变、只换了
		// 格式的逐字文件);认不出是这边导出的(recognized 为 false)先挪进废纸篓。
		put := func(name string, info fs.FileInfo, full []byte, fileSrc uint32, same, oldForm, recognized func([]byte) bool, inherit func() time.Time) {
			path := filepath.Join(dir, name)
			sum := lyricsCRC(full)
			if useState && info != nil {
				if recorded, unchanged := lyricsFileUnchanged(dir, name, info); unchanged && recorded == sum {
					recordLyricsFileFrom(dir, name, info, sum, fileSrc)
					return
				}
			}
			keepTime := false
			if info != nil {
				existing, err := os.ReadFile(path)
				if err == nil && same(existing) {
					recordLyricsFileFrom(dir, name, info, lyricsCRC(existing), fileSrc)
					return
				}
				keepTime = err == nil && oldForm(existing)
				// 盘上这份认不出头部:导入没采纳它(见 importLyricsFrom 的 variantBody),这里要拿缓存里的内容
				// 盖掉它 —— 先挪进废纸篓留一份。
				if err == nil && !recognized(existing) {
					trashFile(path)
				}
			}
			if err := writeLyricsFileAtomic(path, full); err != nil {
				slog.Error("lyrics export: write failed", "file", name, "err", err)
				return
			}
			if keepTime {
				_ = os.Chtimes(path, info.ModTime(), info.ModTime())
			} else if inherit != nil {
				if t := inherit(); !t.IsZero() {
					_ = os.Chtimes(path, t, t)
				}
			}
			if st, err := os.Lstat(path); err == nil {
				recordLyricsFileFrom(dir, name, st, sum, fileSrc)
				if present != nil {
					present[name] = st
				}
			}
		}
		for k, suffix := range lyricsFileSuffixes[:3] {
			name := base + suffix
			if j.pieces[k].n == 0 {
				remove(name)
				continue
			}
			info := statOf(name)
			fileForm := src != 0 && k == 0
			if lineCurrent(j, k, name, info) {
				continue
			}
			if !loadJob(j) {
				slog.Error("lyrics export: skipped an entry, a lyrics body could not be read back", "key", j.key)
				continue nextJob
			}
			fileSrc := uint32(0)
			if fileForm {
				form()
				fileSrc = src
			}
			full := []byte(header + j.variants[k])
			put(name, info, full, fileSrc,
				func(b []byte) bool { return string(b) == string(full) },
				func(b []byte) bool { return j.variants[k] != j.cached[k] && string(b) == header+j.cached[k] },
				func(b []byte) bool { return parseLyricsBytes(b).ok }, nil)
		}
		// 逐字按设置写成一种或几种格式(lyricswordformat.go),设置里没有的格式的文件删掉。每份文件记下写它时缓存内容的指纹,
		// 文件没动过、指纹也一样就不再编码(QRC 那层 3DES 每首都算一遍太慢)。先写后删:写一种格式时,别的格式那份按记录
		// 还是照同样的缓存内容写的(没动过、指纹对得上),新写的这份修改时间就沿用它的 —— 换格式时整库的更新时间不跳到这一刻。
		parts := wordSourceOf(j)
		inheritWordTime := func(f lyricsWordFormat) func() time.Time {
			return func() time.Time {
				var t time.Time
				for _, g := range lyricsWordFormatsAll {
					sname := base + g.suffix()
					sinfo := statOf(sname)
					if g == f || !useState || sinfo == nil || !sinfo.ModTime().After(t) {
						continue
					}
					if lyricsFileUnchangedFrom(dir, sname, sinfo, lyricsWordFileSourceOf(g, header, parts)) {
						t = sinfo.ModTime()
					}
				}
				return t
			}
		}
		for _, f := range lyricsWordFormatsAll {
			name := base + f.suffix()
			if j.pieces[3].n == 0 || !slices.Contains(wordFormats, f) {
				continue
			}
			info := statOf(name)
			wsrc := lyricsWordFileSourceOf(f, header, parts)
			if wordCurrent(name, info, wsrc) {
				continue
			}
			if !loadJob(j) {
				slog.Error("lyrics export: skipped an entry, a lyrics body could not be read back", "key", j.key)
				continue nextJob
			}
			var enc lyricsWordEncoded
			ok := false
			if preEncoded != nil {
				enc, ok = preEncoded[i].files[f]
			}
			if !ok {
				form()
				in := wordInputOf(j)
				in.yrc = j.variants[3]
				enc = encodeLyricsWordFile(f, in)
			}
			plain := enc.plain
			put(name, info, enc.sealed, wsrc,
				func(b []byte) bool { p, ok := openLyricsWordFile(f, b); return ok && p == plain },
				func(b []byte) bool {
					return f == lyricsWordYRC && j.variants[3] != j.cached[3] && string(b) == header+j.cached[3]
				},
				func(b []byte) bool { return lyricsWordFileRecognized(f, b) }, inheritWordTime(f))
		}
		for _, f := range lyricsWordFormatsAll {
			if j.pieces[3].n == 0 || !slices.Contains(wordFormats, f) {
				remove(base + f.suffix())
			}
		}
	}
	if present != nil && useState {
		saveLyricsFileState(dir, present)
	}
	if n := parenBGFileForms.Load() - formsBefore; n > 0 && onlyFolds == nil {
		slog.Info("lyrics export: wrote background vocals back into lyrics files", "entries", n)
	}
	if n := lyricsWordFileEncodes.Load() - encodesBefore; n > 0 && onlyFolds == nil {
		slog.Info("lyrics export: encoded word-timed lyrics files", "files", n, "formats", wordFormats)
	}
}

// writeLyricsFileAtomic 用「同目录临时文件 + 改名」写一份歌词文件——文件要么是旧的完整
// 内容,要么是新的完整内容,不会出现半截。
//
// 为什么这里必须原子、而且比别的缓存文件更要紧:lyrics/ 是歌词六字段的**权威源**
// (01 章),importLyricsFromFiles 启动时只校验头部三行、**正文不校验**、内容不同就覆盖
// 缓存——之前的 os.WriteFile 是"先截断再写",崩溃/断电/磁盘满留下的空文件或半截文件,
// 下次启动就会以「用户文件」的身份把缓存里完整的歌词顶掉,手改过的 manual_lyrics 也在这条
// 路上。同仓 saveEnrichCache 与 Swift 侧 saveEdit(`atomically: true`)早就是这个写法,只有
// 这里没跟上。顺带消掉一个并发坑:exportLyricsFiles 有 8 个调用点、文件写入那段没有锁,两轮
// 导出同时写同一个文件时 WriteFile 会互相截断交错;各写各的临时文件再改名,最后改名的赢、
// 内容完整。
//
// 临时文件名 `<base>.lrc.tmp.随机`:不以任何歌词后缀收尾,所以导入分组(lyricsFileSuffixOf)、
// Swift 侧目录扫描与备份归档(都按 EnrichCacheKeys.lyricsFileSuffixes 过滤)都会自动忽略它;
// 崩溃残留由 importLyricsFromFiles 启动时清扫(isLyricsTempFile)。权限显式补成 0644——
// os.CreateTemp 默认 0600,不补的话用户在 Finder / 编辑器里打开自己的歌词文件会比以前多一层
// 限制(同一用户其实能读,但跟之前导出的 0644 不一致)。不 fsync,跟 saveEnrichCache 一致。
//
// 11 章的「mtime 当最近更新信号」不受影响:调用方仍然先比对全文、逐字节相同就不写,改名
// 后文件的 mtime 就是这次真正写入的时刻,跟 WriteFile 的语义一样。
func writeLyricsFileAtomic(path string, data []byte) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), filepath.Base(path)+".tmp.*")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		os.Remove(tmpName)
		return err
	}
	if err := tmp.Chmod(0o644); err != nil {
		tmp.Close()
		os.Remove(tmpName)
		return err
	}
	if err := tmp.Close(); err != nil {
		os.Remove(tmpName)
		return err
	}
	if err := os.Rename(tmpName, path); err != nil {
		os.Remove(tmpName)
		return err
	}
	return nil
}

// isLyricsTempFile 认 writeLyricsFileAtomic 留下的临时文件(`X.lrc.tmp.123456`):名字里带
// `.tmp.` 且不以任何歌词后缀收尾——后一条是为了绝不把用户自己命名成 "xx.tmp.lrc" 的正常
// 歌词文件当垃圾扫掉。
func isLyricsTempFile(name string) bool {
	return lyricsTempFilePattern.MatchString(name)
}

// lyricsTempFilePattern writeLyricsFileAtomic 的临时文件名(`X.lrc.tmp.123456`:歌词后缀 + `.tmp.` + CreateTemp 填的
// 一段随机串)。只认这一种:歌词目录可以是用户自己指定的,「名字里带 .tmp.」的别的文件不归这边删。
var lyricsTempFilePattern = lazyRE(`^.+\.(lrc|yrc|ttml|qrc|krc)\.tmp\.[A-Za-z0-9]+$`)

// sanitizeLyricsFilename turns a "艺人|歌名|专辑" cache key into a safe,
// readable filename: "|" becomes " - ", then filesystem-unsafe characters are
// replaced with "_". 这不是一个完全无碰撞的转换(比如两个不同专辑各自含 "/" 的
// 位置不同,但替换成 "_" 之后可能撞成同一个字符串;更常见的是这个项目本来就有的
// "同一首歌因大小写不同长出两条缓存条目"这个已知问题——两个只有大小写不同的文件名,
// 在 macOS 默认的大小写不敏感文件系统上其实是同一个文件)。真正的防碰撞在
// exportLyricsFiles 里(按转小写后的文件名分组,组内 ≥2 个不同 key 都加确定性哈希
// 后缀),这个函数本身只负责"字符转义",不负责"保证全局唯一"。
func sanitizeLyricsFilename(key string) string {
	return truncateFilenameBase(sanitizeLyricsFilenameUntruncated(key))
}

// sanitizeLyricsFilenameUntruncated 是上面那个函数不加长度上限的版本。只有一个用途:
// 让 exportLyricsFiles 知道这个 key 在**加上长度上限之前**会落到哪个文件名,好把那份
// 残留删掉。别拿它去拼新文件名。
func sanitizeLyricsFilenameUntruncated(key string) string {
	name := strings.ReplaceAll(key, "|", " - ")
	for _, c := range []string{"/", ":", "*", "?", "\"", "<", ">", "\\"} {
		name = strings.ReplaceAll(name, c, "_")
	}
	return strings.TrimSpace(name)
}

// lyricsFilenameMaxBytes 是文件名 base(不含 .lrc 等后缀)的字节上限。
//
// 单个文件名在 APFS / HFS+ 上限是 **255 字节**(不是字符 —— 一个汉字 3 字节,所以中文
// 名义上只有 85 字),超了 open 直接 ENAMETOOLONG。真正吃紧的不是最终文件名,而是
// writeLyricsFileAtomic 的临时文件 `<base><suffix>.tmp.<随机>`:实测 `.tmp.` 加随机数
// 占 14 字节,最长的后缀 .roma.lrc 占 9 字节,所以 base 的硬上限是 255-14-9 = 232;
// 碰撞消歧还要再接 `~xxxxxx` 7 字节,于是 225。取 200 是留余量。
//
// 这个常量在 Swift 侧 EnrichCacheKeys.filenameMaxBytes 有一份对应值,两边必须同时改:
// Swift 按同样的规则算出文件名去删除条目的导出文件,算不一致就会漏删,而引擎重启
// 时 importLyricsFromFiles 会按**文件头部标签**把残留文件重新导回缓存 —— 表现是"删掉的
// 条目过一会儿自己回来了"。
const lyricsFilenameMaxBytes = 200

// truncateFilenameBase 把文件名 base 截到字节上限,只在 UTF-8 字符边界上切,绝不切出
// 半个字符(那会让文件名带上 U+FFFD,在 Finder 里显示成乱码)。
//
// 截断当然会让两个原本不同的长 key 撞到同一个名字 —— 那正好由 exportLyricsFiles 已有的
// 碰撞消歧接住:它按最终文件名分组,组内 ≥2 个 key 的每一个都接上 crc32(**原始 key**)
// 后缀,所以截断后同名的 key 仍然各写各的文件。
func truncateFilenameBase(name string) string {
	if len(name) <= lyricsFilenameMaxBytes {
		return name
	}
	cut := lyricsFilenameMaxBytes
	for cut > 0 && !utf8.RuneStart(name[cut]) {
		cut--
	}
	// 再 trim 一次:截断点很可能落在空格上,留下尾部空格的文件名在 Finder 里是个坑。
	return strings.TrimSpace(name[:cut])
}
