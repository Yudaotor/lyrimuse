package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// 歌词缓存的改动一律由引擎来做:App 的「歌词管理」、各处「采纳候选」、批量锁定、删除、清空、
// 从自动快照恢复,都不自己写 enrich-cache.json 和 lyrics/ 文件,而是把要做的事写成一份请求交给这里。
// 引擎是这份缓存唯一的写入方,在内存里改完、存盘、同步歌词文件,改完不用重启。
//
// 两个写入方会互相覆盖:引擎每次存盘都是把整份内存 map 写回去,App 在它背后改盘上的文件,
// 下一次存盘就被盖掉。所以别在 App 侧再加直接写缓存或歌词文件的路径,新的改动种类照这里加一个 op。
//
// 通道:<配置目录>/lyrimuse-enrich-requests/ 下,App 原子写 <id>.json(临时名 + 改名),引擎盯着这个目录、一有变化
// 就扫一次(盯不了时每 enrichEditPollInterval 扫一次,见 requestWakeups),按文件名顺序处理,处理完删掉请求、
// 写 <id>.result.json(App 读完删)。
// 后台服务没在跑时,App 跑 `lyrimuse-engine apply-enrich-edit <请求文件>`,先拿单实例锁再走同一段
// applyEnrichEdit,结果打到 stdout。

const (
	enrichEditPollInterval = 250 * time.Millisecond
	// enrichEditStaleAfter:比这更老的请求不再执行。App 等结果最多等十几秒,等不到就已经跟用户报了失败,
	// 过后再悄悄执行会让用户看到一个自己以为没成的改动。
	enrichEditStaleAfter = time.Minute
)

// enrichEditDir 由 main() 设好;空 = 不收请求(CLI 子命令、测试)。
var enrichEditDir string

// 改动序号:每执行一次改动加一,记下被改的 key 在哪个序号上被改(清空 / 恢复记在 enrichEditAllAt)。
// 后台任务(首次解析、升级重试、重评分、机翻)开跑时用 enrichEditStampLocked 记下当时的序号,落盘前用
// enrichEditedSinceLocked 核对:这期间这个 key 被改过,那一轮是按改动之前的状态算的,整轮作废,
// 否则删掉的条目会被写回、刚采纳或手改的歌词会被换回自动结果。由 enrichMu 保护。
var (
	enrichEditSeq   uint64
	enrichEditedAt  = map[string]uint64{}
	enrichEditAllAt uint64
)

// enrichEditNoStamp:不做改动核对(测试与不属于任何一轮后台任务的写入)。
const enrichEditNoStamp = ^uint64(0)

// enrichEditStampLocked 是后台任务开跑时要记下的序号。调用方持 enrichMu。
func enrichEditStampLocked() uint64 { return enrichEditSeq }

// enrichEditedSinceLocked:stamp 之后这个 key 有没有被改过。调用方持 enrichMu。
func enrichEditedSinceLocked(key string, stamp uint64) bool {
	if stamp == enrichEditNoStamp {
		return false
	}
	return enrichEditAllAt > stamp || enrichEditedAt[key] > stamp
}

// markEnrichEditedLocked 记下这几个 key 刚被改过;all = 整份缓存都算(清空、恢复)。调用方持 enrichMu。
func markEnrichEditedLocked(all bool, keys ...string) {
	enrichEditSeq++
	if all {
		enrichEditAllAt = enrichEditSeq
		clear(enrichEditedAt)
		return
	}
	for _, k := range keys {
		enrichEditedAt[k] = enrichEditSeq
	}
}

// enrichRestorePath 是「从自动快照恢复」留下的待采纳文件(见 enrichrestore.go),由 main() / CLI 设好。
var enrichRestorePath string

type enrichEditRequest struct {
	ID   string   `json:"id"`
	Op   string   `json:"op"`
	Key  string   `json:"key,omitempty"`
	Keys []string `json:"keys,omitempty"`

	// save_edit
	Lyrics string  `json:"lyrics,omitempty"`
	Tr     string  `json:"tr,omitempty"`
	Roma   string  `json:"roma,omitempty"`
	YRC    *string `json:"yrc,omitempty"`
	Source string  `json:"source,omitempty"`
	// SourceURL:采纳的候选在源网站上的页面(候选的 source_url,只有 megalobiz、amll、unison 给,按 verifiedLyricSourcePageURL 再核一遍)。
	// 采纳候选时没给或核不过就清掉原来的(那是上一份的页);别的保存来源没变时留着,换了来源时清掉。
	SourceURL string `json:"source_url,omitempty"`
	// Credit:采纳的候选要跟着显示的出处(候选的 credit),写回前再核一遍(lyricsCreditRecord.verified)。save_edit 写进正文的
	// 出处,save_plain_text 写进纯文本的出处。采纳候选时没给就清掉原来的;别的保存来源没变时留着,换了来源时清掉;手改的
	// (不报来源)照 creditAfterHandEdit。
	Credit         lyricsCreditRecord `json:"credit,omitzero"`
	MarkManual     bool               `json:"mark_manual,omitempty"`
	SourceChoice   *string            `json:"source_choice,omitempty"`
	FromManualPick bool               `json:"from_manual_pick,omitempty"`
	// OnDevice:采纳的那条候选的正文读自本机(候选的 on_device)。nil = 没给:来源没变、也不是采纳候选时 LyricsOrigin 留着原值,
	// 否则记成不知道。
	OnDevice *bool `json:"on_device,omitempty"`
	// BG / TrLang:采纳候选时这条候选自己的背景人声轨与译文语言(nil = 不是采纳候选,不动)。
	BG     *string `json:"bg,omitempty"`
	TrLang *string `json:"tr_lang,omitempty"`
	// TrFrom:采纳的候选的译文是从哪个源借来的(候选的 lyrics_tr_from);空 = 候选自带的。借来的照自动选中时那样
	// 记成 borrowed:<源>,不然存下之后被当成自带译文,重新打分时白加分(10 章决策 42)。
	TrFrom string `json:"tr_from,omitempty"`
	// KanaUser:用户手改的假名标注(整份,格式同 lyrics_kana)。nil = 没改,不动;正文换了时对到新正文上(refitUserKana)。
	KanaUser *string `json:"kana_user,omitempty"`

	// save_plain_text
	PlainLyrics       string `json:"plain_lyrics,omitempty"`
	PlainLyricsSource string `json:"plain_lyrics_source,omitempty"`

	// set_instrumental / set_manual_lock / count_manual_lock / confirm_lyrics
	Value bool `json:"value,omitempty"`
	// confirm_lyrics:用户看着的那份正文的指纹(lyricsconfirm.go)。
	LyricsSHA string `json:"lyrics_sha,omitempty"`

	// split_song:Keys 是拆出去的写法;unsplit_song:Keys 里两两之间的拆开记录都删掉;resolve_manual_conflict:Key 是选定的那份手改。

	// import_lyrics_batch(importbatch.go):暂存文件、导入方式、预览表里定下的每一组对到哪个 key。
	Staging     string            `json:"staging,omitempty"`
	Mode        string            `json:"mode,omitempty"`
	ImportItems []importBatchItem `json:"items,omitempty"`
	// WatchFolder:监视文件夹(mode=library)的绝对路径,存进导入库的记录据此记下来源文件(importedLyricsRecord.WatchFiles)。
	WatchFolder string `json:"watch_folder,omitempty"`
	// drop_imported_lyrics(importstore.go):导入库里要删的记录文件名;Value 为真时整个导入库清空;WatchFiles 是监视文件夹里
	// 删掉、挪走的文件(绝对路径),从它们存进来的记录一起作废。
	ImportNames []string `json:"import_names,omitempty"`
	WatchFiles  []string `json:"watch_files,omitempty"`
	// adopt_restore:从自动快照恢复时快照是什么时候打的(Unix 秒),那之后才存进导入库的记录一起作废。
	SnapshotAt int64 `json:"snapshot_at,omitempty"`
	// probe_file_lyrics / write_file_lyrics(lyricswriteback.go):本地音频文件的绝对路径;write 时 Value 为真才覆盖文件里
	// 已有的歌词。Player 是正在放这个文件的播放器(bundle id),Apple Music 的曲目只写歌词文字(writebackWantsPlainText)。
	FilePath string `json:"file_path,omitempty"`
	Player   string `json:"player,omitempty"`
	// Undoable:save_edit / save_plain_text / set_instrumental 留一份撤销记录,结果里回 undo_id;UndoID:undo_edit 撤哪一笔(enrichundo.go)。
	Undoable bool   `json:"undoable,omitempty"`
	UndoID   string `json:"undo_id,omitempty"`
	// importPrepared:import_lyrics_batch 在拿锁之前读好、解析好的暂存(prepareImportBatch),不从请求文件里来。
	importPrepared *importBatchPrepared
}

type enrichEditResult struct {
	ID      string `json:"id"`
	OK      bool   `json:"ok"`
	Error   string `json:"error,omitempty"`
	Changed int    `json:"changed"`
	// purge_plugin_source(pluginsourcepurge.go):Changed 是清空了几首,Scrubbed 是别的条目里去掉它留下的东西的有几条。
	// forget_plugin_source(pluginsourceforget.go):Changed 是去掉了它自报署名的条目有几条。
	Scrubbed int `json:"scrubbed,omitempty"`
	// probe_file_lyrics / write_file_lyrics:ErrorCode 是 lyricswriteback.go 里的错误码,FilePath 是解开软链接之后的
	// 文件,FileHasLyrics 是文件里原本有没有歌词(probe)。
	ErrorCode     string `json:"error_code,omitempty"`
	FilePath      string `json:"file_path,omitempty"`
	FileHasLyrics bool   `json:"file_has_lyrics,omitempty"`
	// ReplacedForeign:write_file_lyrics 写成了、换掉的是别的软件写的歌词(已先备份),App 给遥测记 overwritten。
	ReplacedForeign bool `json:"replaced_foreign,omitempty"`
	// UndoID:带 undoable 的改动成功后,undo_edit 撤这一笔用的 id(enrichundo.go);撤销失败时 ErrorCode 是 undo_expired / undo_changed。
	UndoID string `json:"undo_id,omitempty"`
}

// enrichEditOutcome 是一次改动之后要在锁外做的事。
type enrichEditOutcome struct {
	changed  int
	exports  []string // 要重新导出歌词文件的 key
	trash    []string // 要把歌词文件挪进废纸篓、删掉判决旁路文件的 key(删除)
	dropped  []string // 只删判决旁路文件的 key(清空:歌词文件由 trashAll 按目录整批处理)
	trashAll bool     // 清空:歌词目录里认得出的歌词文件全部挪进废纸篓
	// edited:不导出、不删文件,只改了字段的 key(标纯音乐)。跟 exports / trash 一样记改动序号,在飞的首轮解析
	// 收尾时据此作废,不拿改动之前算好的整条盖回去。
	edited []string
	// followers:changed 里跟着原件一起改的手改副本,回报给 App 的改动数不算它们(界面上说的是「几首」)。
	followers int
	// emptied:exports 里改完正文是空的 key。导出只写有正文的条目,它们导出过的歌词文件要挪进废纸篓,不然下次
	// 启动导入按文件头把正文导回来(「清空 → 恢复」那条路)。见 11 章决策 158。
	emptied []string
	// undo:这一笔的撤销记录(请求带 undoable 时),记下改动序号之后收进 enrichUndos,id 回给 App。
	undo   *enrichUndoRecord
	undoID string
	// errCode:失败时回给 App 的错误码(enrichEditResult.ErrorCode)。
	errCode string
	err     error
}

// applyEnrichEdit 执行一份请求:改内存缓存、存盘、同步歌词文件。常驻进程和 CLI 子命令共用。
func applyEnrichEdit(req enrichEditRequest) enrichEditResult {
	res := enrichEditResult{ID: req.ID}
	enrichMu.Lock()
	loadFailed := enrichLoadFailed
	enrichMu.Unlock()
	if loadFailed {
		// 这一场的缓存没读进来、什么都不落盘(见 refuseEnrichSavesThisRun):改了也存不下,
		// 别让 App 以为改成功了。
		res.Error = errEnrichCacheNotLoaded.Error()
		warnf("enrich edit: op=%s refused: %v", req.Op, errEnrichCacheNotLoaded)
		return res
	}
	// 批量导入的暂存可能有上百 MB:读取、解析放在锁外,锁里只写缓存(importbatch.go)。
	if req.Op == "import_lyrics_batch" {
		req.importPrepared = prepareImportBatch(req)
	}
	var out enrichEditOutcome
	switch req.Op {
	case "count_manual_lock":
		// 只数不改:锁定开关翻面前 App 拿它问会改几首(解锁之前要先问一句)。判据要逐条比主歌词,App 那边主歌词
		// 只在正文小文件里,小文件缺了就比不了;引擎手上是完整的。同一首歌的手改副本跟着原件翻,不算数。
		enrichMu.Lock()
		res.Changed = manualLockOriginalsLocked(manualLockFlipsLocked(req.Value))
		enrichMu.Unlock()
		res.OK = true
		return res
	case "adopt_restore":
		out = adoptRestoreEdit(req.SnapshotAt)
	case "split_song":
		out = splitSongEdit(req.Keys, time.Now())
	case "resolve_manual_conflict":
		out = resolveManualConflictEdit(req.Key, time.Now())
	case "count_plugin_source", "purge_plugin_source", "forget_plugin_source":
		// 按来源整批清,落盘、删文件、出站状态都自己管(pluginsourcepurge.go)。
		return applyPluginSourceEdit(req)
	case "probe_file_lyrics", "write_file_lyrics":
		// 只改音频文件,不动缓存;读缓存、写文件都在锁外。
		return applyLyricsWritebackEdit(req)
	case "confirm_lyrics":
		return applyConfirmLyrics(req)
	case "unsplit_song":
		// 只改用户判断文件,不动缓存:重建之后按证据重新合。
		n, err := unsplitSongEdit(req.Keys)
		if err != nil {
			res.Error = err.Error()
			warnf("enrich edit: op=%s failed: %v", req.Op, err)
			return res
		}
		res.OK, res.Changed = true, n
		log.Printf("enrich edit: op=%s changed=%d", req.Op, n)
		return res
	default:
		enrichMu.Lock()
		out = applyEnrichEditLocked(req)
		if out.err == nil && out.changed > 0 {
			enrichDirty = true
			touched := append(append(append([]string{}, out.exports...), out.trash...), out.edited...)
			if req.Key != "" {
				touched = append(touched, req.Key)
			}
			markEnrichEditedLocked(req.Op == "clear_all", touched...)
			if out.undo != nil {
				out.undoID = storeEnrichUndoLocked(out.undo, enrichEditSeq)
			}
			for _, k := range out.exports {
				if e, ok := enrichCache.get(k); ok && e.Lyrics.IsZero() {
					out.emptied = append(out.emptied, k)
				}
			}
		}
		enrichMu.Unlock()
	}
	if out.err != nil {
		res.Error, res.ErrorCode = out.err.Error(), out.errCode
		warnf("enrich edit: op=%s failed: %v", req.Op, out.err)
		return res
	}
	if out.changed > 0 {
		// 先把删掉的那几首的文件挪走、再存盘导出:导出只写还在缓存里的条目,顺序反过来也不会复活
		// 它们,但先挪走能让「存盘之后盘上就是最终状态」这件事不依赖导出的实现细节。
		for _, k := range out.trash {
			for _, path := range lyricsFilesOwnedBy(k) {
				trashFile(path)
			}
			removeDecisionSidecar(k)
			removeSongSharePre(k)
		}
		for _, k := range out.dropped {
			removeDecisionSidecar(k)
			removeSongSharePre(k)
		}
		if out.trashAll {
			trashAllLyricsFiles()
		}
		for _, k := range out.emptied {
			for _, path := range lyricsFilesOwnedBy(k) {
				trashFile(path)
			}
		}
		saveErr := saveEnrichCacheChecked()
		exportLyricsFilesFor(out.exports...)
		nudgeEnrichPush()
		if saveErr != nil {
			if enrichNotify == nil {
				// CLI 子命令:进程一退,内存里的改动就没了,这次确实没生效。
				res.Error = saveErr.Error()
				log.Printf("enrich edit: op=%s applied but not saved: %v", req.Op, saveErr)
				return res
			}
			// 常驻进程:内存里已经改了,下一次存盘照样写出去。这时回失败,App 说没改成、改动过后却悄悄生效,
			// 所以按成功回,只在日志里记一笔。
			warnf("enrich edit: op=%s applied, save deferred: %v", req.Op, saveErr)
		}
	}
	res.OK = true
	res.Changed = out.changed - out.followers
	res.UndoID = out.undoID
	log.Printf("enrich edit: op=%s changed=%d", req.Op, out.changed)
	return res
}

// applyEnrichEditLocked 改内存里的缓存。调用方持 enrichMu。
func applyEnrichEditLocked(req enrichEditRequest) enrichEditOutcome {
	switch req.Op {
	case "save_edit":
		if req.Key == "" {
			return enrichEditOutcome{err: fmt.Errorf("save_edit: empty key")}
		}
		sharing := songEntitySharing()
		var undo *enrichUndoRecord
		if req.Undoable {
			undo = beginEnrichUndoLocked(req.Key, sharing)
		}
		e, existed := enrichCache.get(req.Key)
		if err := applySaveEdit(&e, req); err != nil {
			return enrichEditOutcome{err: err}
		}
		// 缓存里没有这首(App 退回按归一化 key 发的保存):新建的条目记上解析时刻。TS 为 0 在 App 那边是
		// 「还没解析完」,引擎的重搜节流也从 TS 起算。
		if !existed {
			e.TS = time.Now().Unix()
		}
		enrichCache.set(req.Key, e)
		cancelInFlightEnrichLocked(req.Key)
		// 用户在这首上采用了别的歌词:导入库里那份作废,不然下一轮选词又把它挑回来(importstore.go)。
		if req.Source != importLyricsSource {
			dropImportedLyricsForSongCapturing(req.Key, undo.importedCapture())
		}
		exports := []string{req.Key}
		if sharing {
			exports = append(exports, shareManualEditLocked(req.Key, time.Now())...)
		}
		undo.finishLocked(exports)
		return enrichEditOutcome{changed: len(exports), exports: exports, undo: undo}
	case "import_lyrics_batch":
		return applyImportBatchLocked(req)
	case "drop_imported_lyrics":
		if len(req.WatchFiles) > 0 {
			return enrichEditOutcome{changed: dropImportedLyricsFromWatchFiles(req.WatchFiles)}
		}
		return enrichEditOutcome{changed: dropImportedLyricsFiles(req.ImportNames, req.Value)}
	case "save_plain_text":
		if req.Key == "" {
			return enrichEditOutcome{err: fmt.Errorf("save_plain_text: empty key")}
		}
		var undo *enrichUndoRecord
		if req.Undoable {
			undo = beginEnrichUndoLocked(req.Key, false)
		}
		e, existed := enrichCache.get(req.Key)
		credit := req.Credit.verified()
		if req.PlainLyricsSource == "" && credit.IsZero() {
			credit = creditAfterHandEdit(e.LyricsCredit, e.Lyrics.String(), req.PlainLyrics)
			if credit.IsZero() {
				credit = creditAfterHandEdit(e.PlainLyricsCredit, e.PlainLyrics.String(), req.PlainLyrics)
			}
		}
		e.setPlainLyrics(bt(req.PlainLyrics), req.PlainLyricsSource, credit)
		// 同 save_edit:存进来一份纯文本就撤掉纯音乐标记。
		if strings.TrimSpace(req.PlainLyrics) != "" {
			e.Instrumental = false
		}
		// 同 save_edit:缓存里没有这首时新建的条目记上解析时刻(TS 为 0 在 App 那边一直是「还在搜」),
		// 在飞的那一轮停掉(11 章决策 54)。
		if !existed {
			e.TS = time.Now().Unix()
		}
		enrichCache.set(req.Key, e)
		cancelInFlightEnrichLocked(req.Key)
		if req.PlainLyricsSource != importLyricsSource {
			dropImportedLyricsForSongCapturing(req.Key, undo.importedCapture())
		}
		undo.finishLocked(nil)
		return enrichEditOutcome{changed: 1, undo: undo}
	case "undo_edit":
		return undoEnrichEditLocked(req.UndoID)
	case "set_instrumental":
		// 单个 key(详情页、搜索面板)或一串 keys(歌词管理多选「全部标为纯音乐」:一次请求改完,App 只重读一遍缓存)。
		keys := req.Keys
		if req.Key != "" {
			keys = append([]string{req.Key}, keys...)
		}
		if len(keys) == 0 {
			return enrichEditOutcome{err: fmt.Errorf("set_instrumental: empty key")}
		}
		if songEntitySharing() {
			keys = withShareGroupMatesLocked(keys)
		}
		// 一次几首也只留一份记录、每首一条;撤销时有一首对不上就整笔拒绝(见 11 章决策 178)。
		var undo *enrichUndoRecord
		if req.Undoable {
			undo = beginEnrichUndoKeysLocked(keys)
		}
		changed := 0
		missing := ""
		var edited []string
		for _, k := range keys {
			e, existed := enrichCache.get(k)
			if !existed {
				// 缓存里还没有这首(刚开播、首轮解析没写回,或者本来就不进缓存的播客):不凭空建条目。建出来的没有解析时刻,
				// 还会让在飞的首轮解析作废,撤标之后一直停在「搜索中」。撤标本来就没什么可撤;标上的跳过这首,一首都没标上才回报失败。
				if req.Value && missing == "" {
					missing = k
				}
				continue
			}
			// 真撤掉了一个标记就记下「用户说这首不是纯音乐」,自动加标的路径不再标回去;重新标上时作废。
			switch {
			case req.Value:
				e.InstrumentalCleared = false
			case e.Instrumental:
				e.InstrumentalCleared = true
			}
			e.Instrumental = req.Value
			e.InstrumentalOneSource, e.InstrumentalRecheckCount = false, 0
			enrichCache.set(k, e)
			cancelInFlightEnrichLocked(k)
			edited = append(edited, k)
			changed++
		}
		if changed == 0 && missing != "" {
			return enrichEditOutcome{err: fmt.Errorf("set_instrumental: %q is not in the cache yet", missing)}
		}
		undo.finishLocked(edited)
		return enrichEditOutcome{changed: changed, edited: edited, undo: undo}
	case "set_manual_lock":
		flipped := manualLockFlipsLocked(req.Value)
		for _, k := range flipped {
			e := enrichCache.at(k)
			e.ManualLyrics = req.Value
			enrichCache.set(k, e)
		}
		// 导出的 .lrc 文件头里那行 [manual:1] 是这个标记的第二份存档,importLyricsFromFiles 会拿它把缓存
		// 改回去,所以这几首的文件要一起重写。
		return enrichEditOutcome{changed: len(flipped), exports: flipped, followers: len(flipped) - manualLockOriginalsLocked(flipped)}
	case "delete":
		var removed []string
		for _, k := range req.Keys {
			if !enrichCache.has(k) {
				continue
			}
			enrichCache.del(k)
			cancelInFlightEnrichLocked(k)
			removed = append(removed, k)
		}
		return enrichEditOutcome{changed: len(removed), trash: removed}
	case "clear_all":
		keys := make([]string, 0, enrichCache.size())
		for k := range enrichCache.keys() {
			cancelInFlightEnrichLocked(k)
			keys = append(keys, k)
		}
		enrichCache = newEnrichMap(0)
		canonicalMemoReset()
		// changed 至少记 1:缓存本来就空时也要清歌词目录(那里可能还有上次没清干净的文件),清空的语义是两边都空。
		return enrichEditOutcome{changed: max(len(keys), 1), dropped: keys, trashAll: true}
	}
	return enrichEditOutcome{err: fmt.Errorf("unknown op %q", req.Op)}
}

// applySaveEdit 是「保存编辑 / 采纳一条候选」对一条缓存记录的全部改动。规则逐条对应原先 App 侧的
// EnrichCacheStore.saveEdit,各条的来由见 docs/features/11 章「编辑保存的字段规则」。
func applySaveEdit(e *enrichEntry, req enrichEditRequest) error {
	// 粘进来的正文带逐字写法:正文换成洗过的,逐字时间以正文里的为准(见 wordtimedlrc.go)。
	if lines, yrc, ok := splitWordTimedLRC(req.Lyrics); ok {
		req.Lyrics = lines
		if yrc != "" {
			req.YRC = &yrc
		}
	}
	oldLyrics, oldYRC, oldRoma := e.Lyrics, e.LyricsYRC, e.LyricsRoma
	oldRomaUser := e.LyricsRomaUser
	// 正文的字改了、机翻原样交回来(用户没动那一格,或只跟着正文挪了时间戳):那份机翻对的是旧正文,清掉留给重翻,
	// 同 lyrics/ 文件夹导入那条规则(importLyricsFrom,10 章决策 92)。只挪了正文时间戳的不清。
	if req.Tr != "" && req.TrFrom == "" && e.LyricsTrSource == lyricsTrSourceMachine &&
		!e.Lyrics.EqualString(req.Lyrics) && !sameLRCLineTexts(e.Lyrics.String(), req.Lyrics) &&
		(e.LyricsTr.EqualString(req.Tr) || sameLRCLineTexts(e.LyricsTr.String(), req.Tr)) {
		req.Tr, req.TrLang = "", nil
	}
	// 译文换了内容:描述旧译文的语言、来源、机翻节流与重试计数一起清掉,别拿旧译文的记录给新内容背书。
	// 只挪了时间戳、每行文字没变(歌词管理改正文时间戳,译文跟着挪)不算换内容,语言和来源留着。
	if !e.LyricsTr.EqualString(req.Tr) {
		if !sameLRCLineTexts(e.LyricsTr.String(), req.Tr) {
			e.LyricsTrLang, e.LyricsTrSource = "", ""
		}
		e.TranslationTS, e.TranslationRetryCount = 0, 0
	}
	// 正文改了、罗马音原样交回来(用户没动那一格):那份罗马音描述的是旧正文,清掉;用户手改过、那一句正文没变的留着。
	roma := req.Roma
	if roma != "" && !e.Lyrics.EqualString(req.Lyrics) && e.LyricsRoma.EqualString(roma) {
		roma = ""
		if !req.FromManualPick {
			roma = userRomaForNewLyrics(req.Roma, oldRomaUser, e.Lyrics.String(), req.Lyrics)
		}
	}
	// 背景人声挂在旧正文的行头上:采纳候选时换成候选自己那一份(取的就是当前的 TTML 附属内容解析器);
	// 别的保存,正文或逐字换了、背景人声的行头又挂不上新正文了才清掉 —— 只改字时行头都在,留着。
	newYRC := e.LyricsYRC
	if req.YRC != nil {
		newYRC = bt(*req.YRC)
	}
	if req.BG != nil {
		e.LyricsBG, e.LyricsBGChecked = bt(*req.BG), lyricsBGParserVersion
	} else if (!e.Lyrics.EqualString(req.Lyrics) || !newYRC.Equal(e.LyricsYRC)) && !backgroundAlignsWithLyrics(e.LyricsBG.String(), newYRC.String(), req.Lyrics) {
		e.LyricsBG = bodyText{}
	}
	e.Lyrics, e.LyricsTr, e.LyricsRoma = bt(req.Lyrics), bt(req.Tr), bt(roma)
	// 存进来一份能显示的歌词,纯音乐标记跟着撤掉:标记优先于歌词(fields、App 的 makeLyrics),不撤的话这份词存了也不显示。
	if strings.TrimSpace(req.Lyrics) != "" {
		e.Instrumental = false
	}
	if req.TrLang != nil {
		e.LyricsTrLang = *req.TrLang
	}
	if req.TrFrom != "" && req.Tr != "" {
		e.LyricsTrSource = lyricsTrSourceBorrowedPrefix + req.TrFrom
	}
	e.ManualLyrics = req.MarkManual
	// nil = 不动;空串 = 显式清掉(交回算法自由选源)。
	if req.SourceChoice != nil {
		e.LyricsSourceChoice = *req.SourceChoice
	}
	// nil = 不动;空串 = 清掉逐字时间轴。
	if req.YRC != nil {
		e.LyricsYRC = bt(*req.YRC)
	}
	// 借来的假名标注对到新正文上,对不上的行去掉;采纳了别的候选就当没问过,播放到时再补问(kanabackfill.go)。
	if !oldLyrics.Equal(e.Lyrics) || !oldYRC.Equal(e.LyricsYRC) {
		e.LyricsKana = refitLyricsKana(e.LyricsKana, e.Lyrics.String(), e.LyricsYRC.String())
		if req.FromManualPick {
			e.LyricsKanaChecked = 0
		}
	}
	if req.KanaUser != nil {
		e.LyricsKanaUser = *req.KanaUser
	} else if req.FromManualPick {
		e.LyricsKanaUser = ""
	} else if !oldLyrics.Equal(e.Lyrics) || !oldYRC.Equal(e.LyricsYRC) {
		e.LyricsKanaUser = refitUserKana(e.LyricsKanaUser, e.Lyrics.String(), e.LyricsYRC.String())
	}
	e.LyricsRomaUser = ""
	if req.MarkManual && !req.FromManualPick {
		e.LyricsRomaUser = userRomaLines(roma, oldRomaUser, oldRoma.String())
	}
	if e.LyricsRomaUser != "" {
		pinExportRoma(req.Key, e)
	}
	switch page := verifiedLyricSourcePageURL(req.Source, req.SourceURL); {
	case page != "":
		e.LyricsSourceURL = page
	case req.FromManualPick || req.Source != e.LyricsSource:
		e.LyricsSourceURL = ""
	}
	// 采纳的候选、手改的正文都不是当时记下的那一条取回来的了。
	if req.FromManualPick || req.Source != e.LyricsSource {
		e.LyricsRefetch = lyricsRefetchRecord{}
	}
	switch credit := req.Credit.verified(); {
	case !req.FromManualPick && req.Source == "" && credit.IsZero():
		e.LyricsCredit = creditAfterHandEdit(e.LyricsCredit, oldLyrics.String(), req.Lyrics)
	case req.FromManualPick || req.Source != e.LyricsSource:
		e.LyricsCredit = credit
	}
	switch {
	case req.OnDevice != nil:
		e.LyricsOrigin = lyricsOriginOf(*req.OnDevice)
	case req.FromManualPick || req.Source != e.LyricsSource:
		e.LyricsOrigin = ""
	}
	e.LyricsSource = req.Source
	// 用户直接改的这一条是原件,不再是从别的写法同步过来的副本。
	e.LyricsEntityOrigin = ""
	// 「手动采纳的候选」留内容指纹,供「手动选定歌词后锁定」追溯;别的保存一律清掉(旧指纹已不描述新正文)。
	e.ManualPickSHA = ""
	if req.FromManualPick {
		e.ManualPickSHA = manualPickFingerprint(req.Lyrics)
		// 原样采纳的候选按源给的内容处理(lyricsHandEdited):罗马音过一遍跟自动选中时同样的规则,
		// 演唱者标注按新正文重新问一次。
		e.dropHokkienRoma()
		e.dropUnusableCantoneseRoma()
		e.maybeGenerateLookupRoma()
	}
	return nil
}

// lyricLineHeadRe:一行开头的时间戳,YRC 的 [行始,行长] 或 LRC 连着的 [mm:ss.xx]。
var lyricLineHeadRe = lazyRE(`^(?:\[\d+,\d+\]|(?:\[\d+:\d+(?:[.:]\d+)?\])+)`)

// sameLineHeads:两份正文逐行比,行数一样、每行开头的时间戳一样(没有时间戳的行整行一样)—— 只改了字。
func sameLineHeads(a, b string) bool {
	la, lb := splitLyricLines(a), splitLyricLines(b)
	if len(la) != len(lb) {
		return false
	}
	for i := range la {
		ha, hb := lyricLineHeadRe.FindString(la[i]), lyricLineHeadRe.FindString(lb[i])
		if ha != hb || (ha == "" && la[i] != lb[i]) {
			return false
		}
	}
	return true
}

// manualPickShouldFlip:「手动选定歌词后锁定」开关翻到 locking 时,这条要不要跟着翻。用户采纳过、
// 他选的那一份还在(指纹对得上),而且当前锁定状态跟目标相反。跟 Swift 侧 ManualPickLock.shouldFlip 同一判据。
func manualPickShouldFlip(sha, lyrics string, isLocked, locking bool) bool {
	return sha != "" && sha == manualPickFingerprint(lyrics) && isLocked != locking
}

// manualLockFlipsLocked:开关翻到 locking 时要跟着翻的 key,按字典序。set_manual_lock 翻的、count_manual_lock 数的都是这一份。
// 调用方持 enrichMu。
func manualLockFlipsLocked(locking bool) []string {
	var keys []string
	for k, e := range enrichCache.all() {
		// 先看元数据:正文可能退回在小文件里,只给选过源、锁定状态要翻的那几条取正文。
		if e.ManualPickSHA == "" || e.ManualLyrics == locking {
			continue
		}
		if manualPickShouldFlip(e.ManualPickSHA, e.Lyrics.String(), e.ManualLyrics, locking) {
			keys = append(keys, k)
		}
	}
	sort.Strings(keys)
	return keys
}

// manualLockOriginalsLocked:keys 里不是同步出去的副本的几条。副本带着原件的手改标记和采纳指纹,锁定开关翻的时候跟着原件
// 一起翻(不然下一轮同步看它跟原件不一致又要重抄),只是不算进「几首」。调用方持 enrichMu。
func manualLockOriginalsLocked(keys []string) int {
	n := 0
	for _, k := range keys {
		if enrichCache.at(k).LyricsEntityOrigin == "" {
			n++
		}
	}
	return n
}

// cancelInFlightEnrichLocked 取消这个 key 还在飞的解析,免得它搜完把刚做的改动盖掉。调用方持 enrichMu。
func cancelInFlightEnrichLocked(key string) {
	if cancel, ok := enrichCancelFuncs[key]; ok {
		cancel()
	}
}

// adoptRestoreEdit:「从自动快照恢复」已经把歌词文件铺进歌词目录、把非歌词字段留在待采纳文件里,
// 这里把两样都收进缓存(字段先采纳,歌词文件赢),再整份导出。启动迁移水位作废:恢复进来的是更早
// 形态的数据,下次启动让存量迁移照常全量跑。
// snapshotAt > 0:从自动快照恢复,快照之后才存进导入库的记录作废(导入前打的快照就是撤销那次导入,不作废的话那批记录下一轮
// 选词带着加分又被挑回来)。
func adoptRestoreEdit(snapshotAt int64) enrichEditOutcome {
	// 先记一次改动序号再采纳:采纳字段、导入几千个文件要几秒,这期间收尾的首轮解析带着旧序号,不先记就核对得过,
	// 会把刚恢复的条目盖掉。收完再记一次,把这几秒里起跑的也作废。
	enrichMu.Lock()
	markEnrichEditedLocked(true)
	enrichMu.Unlock()
	adopted := enrichRestorePath != "" && adoptEnrichRestore(enrichRestorePath)
	if snapshotAt > 0 {
		dropImportedLyricsSince(snapshotAt)
	}
	// 常驻进程运行中:不清歌词临时文件,可能是另一轮导出正写到一半的(见 importLyricsFromOpts)。
	imported := len(importLyricsFromOpts(lyricsDir(), true, false))
	if adopted || imported > 0 {
		invalidateMigrationState("restored from a lyrics snapshot")
	}
	enrichMu.Lock()
	enrichDirty = true
	markEnrichEditedLocked(true)
	enrichMu.Unlock()
	saveEnrichCache()
	exportLyricsFiles()
	nudgeEnrichPush()
	return enrichEditOutcome{changed: imported}
}

// nudgeEnrichPush 让主循环立刻重推一拍,正在放的那首马上带上改过的歌词。CLI 子命令里没有主循环,空操作。
func nudgeEnrichPush() {
	if enrichNotify == nil {
		return
	}
	select {
	case enrichNotify <- struct{}{}:
	default:
	}
}

// trashFile 把一个歌词文件挪进废纸篓(~/.Trash),删错了还能捞回来。挪不过去(跨卷、没有废纸篓)就直接删:
// 残留文件会在下次启动被 importLyricsFromFiles 当成用户文件,把刚删掉的条目复活。
func trashFile(path string) {
	if home, err := os.UserHomeDir(); err == nil {
		trash := filepath.Join(home, ".Trash")
		name := filepath.Base(path)
		dst := filepath.Join(trash, name)
		if _, err := os.Stat(dst); err == nil {
			ext := filepath.Ext(name)
			dst = filepath.Join(trash, fmt.Sprintf("%s %d%s", strings.TrimSuffix(name, ext), time.Now().UnixNano(), ext))
		}
		if err := os.Rename(path, dst); err == nil {
			return
		}
	}
	_ = os.Remove(path)
}

// trashAllLyricsFiles 把歌词目录里认得出的歌词文件(lyricsAllFileSuffixes 那些后缀)全部挪进废纸篓。只认后缀:这个目录是用户
// 可以自己指定的,可能还放着别的东西。
func trashAllLyricsFiles() {
	dir := lyricsDir()
	if dir == "" {
		return
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, ent := range entries {
		if ent.IsDir() || lyricsFileSuffixOf(ent.Name()) == "" {
			continue
		}
		// 只挪头部认得出的(这边导出的):目录可以是用户自己指定的,同后缀的别的文件不归「清空」管。
		path := filepath.Join(dir, ent.Name())
		if data, err := os.ReadFile(path); err != nil || !lyricsFileRecognized(ent.Name(), data) {
			continue
		}
		trashFile(path)
	}
}

// setEnrichEditDir 登记请求目录并建好它。只有常驻进程调用。
func setEnrichEditDir(dir string) {
	enrichEditDir = dir
	if dir != "" {
		noteFileErr("mkdir", dir, os.MkdirAll(dir, 0o700))
	}
}

// startEnrichEditWatcher 请求目录一变就扫一次,由 run() 单开 goroutine,ctx 取消时退出。
func startEnrichEditWatcher(ctx context.Context) {
	if enrichEditDir == "" {
		return
	}
	writes, ticker := requestWakeups(ctx, enrichEditDir, enrichEditPollInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-writes:
		case <-ticker.C:
		}
		processEnrichEditRequests()
	}
}

// processEnrichEditRequests 处理目录里全部待办请求,按文件名顺序(App 用时间戳开头的 id,顺序即提交顺序)。
func processEnrichEditRequests() {
	entries, err := os.ReadDir(enrichEditDir)
	if err != nil {
		return
	}
	var names []string
	for _, ent := range entries {
		name := ent.Name()
		if !ent.IsDir() && strings.HasSuffix(name, enrichEditClaimedSuffix) {
			// 认领之后进程退了,没执行完的那条:过期后清掉。
			if info, err := ent.Info(); err == nil && time.Since(info.ModTime()) > enrichEditStaleAfter {
				_ = os.Remove(filepath.Join(enrichEditDir, name))
			}
			continue
		}
		if ent.IsDir() || !strings.HasSuffix(name, ".json") {
			continue
		}
		if strings.HasSuffix(name, ".result.json") {
			// App 读完就删;还留着的是它早已不等的(等不到结果就走了),过期后清掉。
			if info, err := ent.Info(); err == nil && time.Since(info.ModTime()) > enrichEditStaleAfter {
				_ = os.Remove(filepath.Join(enrichEditDir, name))
			}
			continue
		}
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		path := filepath.Join(enrichEditDir, name)
		// 先改名认领再读:App 等不到结果会删请求文件撤回,读完再删的话撤回落在读和删之间时 App 报「无响应」、
		// 改动照样执行。改名失败就是 App 已经撤回了,这条不执行。
		claimed := path + enrichEditClaimedSuffix
		if err := os.Rename(path, claimed); err != nil {
			continue
		}
		info, err := os.Stat(claimed)
		if err != nil {
			continue
		}
		data, err := os.ReadFile(claimed)
		_ = os.Remove(claimed)
		if err != nil {
			noteFileErr("read", claimed, err)
			continue
		}
		id := strings.TrimSuffix(name, ".json")
		var res enrichEditResult
		if time.Since(info.ModTime()) > enrichEditStaleAfter {
			log.Printf("enrich edit: dropped a stale request id=%s", id)
			continue
		}
		var req enrichEditRequest
		if err := json.Unmarshal(data, &req); err != nil {
			noteFileErr("decode", path, err)
			res = enrichEditResult{ID: id, Error: "unreadable request: " + err.Error()}
		} else {
			req.ID = id
			res = applyEnrichEdit(req)
		}
		writeEnrichEditResult(filepath.Join(enrichEditDir, id+".result.json"), res)
	}
}

// enrichEditClaimedSuffix:引擎认领(改名)之后的请求文件后缀。不以 .json 结尾,下一轮扫描不会再当成待办。
const enrichEditClaimedSuffix = ".json.claimed"

// writeEnrichEditResult 原子写结果文件:App 在轮询它,不能读到半截。
func writeEnrichEditResult(path string, res enrichEditResult) {
	data, _ := json.Marshal(res)
	if err := writeFileAtomic(path, data); err != nil {
		warnf("enrich edit: write result failed: %v", err)
	}
}

// runApplyEnrichEditCLI 是 `lyrimuse-engine apply-enrich-edit <请求文件>`:后台服务没在跑时 App 用它执行同一份请求。
// 结果 JSON 打到 stdout;常驻实例在跑(拿不到单实例锁)时拒绝,免得两个实例各写各的缓存。
func runApplyEnrichEditCLI(args []string) {
	emit := func(res enrichEditResult) {
		data, _ := json.Marshal(res)
		fmt.Println(string(data))
	}
	if len(args) != 1 {
		emit(enrichEditResult{Error: "usage: lyrimuse-engine apply-enrich-edit <request.json>"})
		os.Exit(2)
	}
	data, err := os.ReadFile(args[0])
	if err != nil {
		emit(enrichEditResult{Error: err.Error()})
		os.Exit(1)
	}
	var req enrichEditRequest
	if err := json.Unmarshal(data, &req); err != nil {
		emit(enrichEditResult{Error: "unreadable request: " + err.Error()})
		os.Exit(1)
	}
	// 撤销记录只在常驻进程内存里,这个进程一退就没了:不发 undo_id。
	req.Undoable = false
	cfgDir := configDir()
	if cfgDir == "" {
		emit(enrichEditResult{ID: req.ID, Error: "cannot resolve the config directory"})
		os.Exit(1)
	}
	if !ensureExclusiveForMaintenance(cfgDir) {
		emit(enrichEditResult{ID: req.ID, Error: "engine is running"})
		os.Exit(1)
	}
	setFeatures(loadFeatureFlags(filepath.Join(cfgDir, clientName+"-features.json")))
	defaultLyricsDir = filepath.Join(cfgDir, "lyrics")
	setLyricsDir(resolveLyricsDir(features().LyricsDir))
	enrichRestorePath = filepath.Join(cfgDir, clientName+"-enrich-restore.json")
	setOneShotPluginCoverDir(cfgDir)
	loadMigrationState(filepath.Join(cfgDir, clientName+"-migrations.json"))
	loadEnrichCache(filepath.Join(cfgDir, clientName+"-enrich-cache.json"))
	res := applyEnrichEdit(req)
	emit(res)
	if !res.OK {
		os.Exit(1)
	}
}
