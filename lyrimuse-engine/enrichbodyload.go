package main

import (
	"log"
	"log/slog"
	"os"
	"runtime"
	"sync"
	"time"
)

// 主缓存里的**精简条目**:形状跟精简索引那一条一样(`leanForIndex`)—— 带 `body_crc` 和位图,正文(主歌词 / 逐字 /
// 译文 / 罗马音 / 纯文本 / 背景人声)不在主缓存里,在这首歌的正文小文件里(`lyrimuse-lyrics-bodies/`,见 enrichindex.go)。
//
// 为什么:主缓存 86% 是正文(8600 多条时 107 MB 里约 93 MB),而正文小文件里本来就有一模一样的一份,
// 每次保存都把这 93 MB 重新编码、重写一遍。主缓存只存元数据之后,一次保存只写二十来 MB。
//
// 加载时把正文补回来(`hydrateEnrichBodies`),补完清掉 `body_crc` / `body_fields`:内存里的条目跟
// 完整格式读进来的**一模一样**,读正文的几十处代码都不用知道磁盘上是哪种格式。一份文件里两种条目可以
// 混着(判据是逐条有没有 `body_crc`),完整格式的旧文件照常能读。
//
// 正文小文件的三种情况:
//   - 文件自洽(文件里记的校验值 = 按内容重算的)、跟主缓存记的一致 → 用它。
//   - 文件自洽、但跟主缓存记的**不一致** → 也用它:保存的顺序是先写正文小文件、再写主缓存,两步之间
//     被打断(强杀 / 断电)时,小文件是新的那一份,主缓存还是旧的。
//   - 文件缺失或不自洽 → 这一条没有正文(主歌词也没有)。常驻进程紧接着会从 lyrics/ 文件夹对账
//     (`importLyricsFromFiles`),那里有主歌词 / 译文 / 罗马音 / 逐字这几种文件,能补回来的都会补回来。
//     这几首记进 enrichBodiesToRewrite,下一次保存不管正文变没变都重写正文小文件。
//
// 正文小文件并发读(8000 多个小文件串行读要一秒多,比读一份完整格式的主缓存还慢)。常驻引擎读完一份就只留校验值、
// 标记和位置(btFromSide),全库正文不在内存里过一遍。

// enrichBodyLoadWorkers 并发读正文小文件的上限。
const enrichBodyLoadWorkers = 8

// bodyHydrateStats 一次加载里精简条目的去向,给启动日志用。
type bodyHydrateStats struct {
	lean, restored, newer, missing int
	missingKeys                    []string // 最多记 3 条,日志里点名
	// missingSet:正文小文件缺失或损坏的全部 key。启动那次导入按它让 lyrics/ 里的文件补回正文。
	missingSet map[string]bool
	// missingCRC:这几条在主缓存里记的正文校验值(body_crc)。导入补回的正文算出同一个值,就是引擎自己那一份。
	missingCRC map[string]uint32
	// unreadable:文件在、却读不出来(I/O 错误,不是不存在、也不是内容坏了)的正文小文件路径。常驻进程加载时
	// 把它们挪到旁边(moveUnreadableBodiesAside),免得下一次保存拿只剩主歌词的内容把它们盖掉。
	unreadable []string
	// full:正文还整块写在主缓存里的条目(老格式)。非零时第一次改写成精简格式之前要先留一份备份。
	full int
}

func (s bodyHydrateStats) log() {
	if s.lean == 0 {
		return
	}
	log.Printf("cache: restored lyrics bodies of %d lean entries from side files (%d newer than the cache)", s.restored+s.newer, s.newer)
	if s.missing > 0 {
		slog.Warn("cache: lyrics body side files missing or damaged, keeping only the main lyrics until the lyrics folder refills them",
			"entries", s.missing, "examples", s.missingKeys)
	}
}

// moveUnreadableBodiesAside 把读不出来的正文小文件挪到旁边(`.unreadable-<时间>`),留给手工救回:那几条这一场只剩
// 主歌词,导入会从 lyrics/ 补回四块正文,但纯文本和背景人声只在这些文件里。挪不走只记一笔。
func moveUnreadableBodiesAside(paths []string) {
	suffix := ".unreadable-" + time.Now().Format("20060102-150405")
	for _, p := range paths {
		if !pinBodiesAt(p, nil) {
			continue
		}
		if err := os.Rename(p, p+suffix); err != nil {
			slog.Error("lyrics bodies: could not move an unreadable side file aside", "path", p, "err", err)
			continue
		}
		slog.Warn("lyrics bodies: side file unreadable, moved aside", "path", p+suffix)
	}
}

// hydrateEnrichBodies 把 m 里的精简条目补回正文(原地改 m),dir 是正文小文件目录。
func hydrateEnrichBodies(m enrichMap, dir string) bodyHydrateStats {
	var keys []string
	full := 0
	for k, e := range m.brief() {
		switch {
		case e.BodyCRC != 0:
			keys = append(keys, k)
		case !e.LyricsYRC.IsZero() || !e.LyricsTr.IsZero() || !e.LyricsRoma.IsZero() || !e.PlainLyrics.IsZero():
			full++
		}
	}
	st := bodyHydrateStats{lean: len(keys), full: full}
	if len(keys) == 0 {
		return st
	}
	type loaded struct {
		ok     bool
		crc    uint32
		fields [bodyFieldCount]bodyText
		err    error
	}
	bodies := make([]loaded, len(keys))
	workers := min(enrichBodyLoadWorkers, runtime.NumCPU(), len(keys))
	next := make(chan int)
	var wg sync.WaitGroup
	for range workers {
		wg.Add(1)
		go func() {
			defer wg.Done()
			buf := bodyFileBufs.Get().(*bodyFileBuf)
			defer buf.release()
			for i := range next {
				path, b := bodySidePath(dir, keys[i]), &bodies[i]
				if b.ok, b.err = buf.load(path); !b.ok {
					continue
				}
				b.crc = buf.crc
				file := bodyPathOf(path)
				for f, s := range buf.fields {
					b.fields[f] = btFromSide(s, file, bodyField(f))
				}
			}
		}()
	}
	for i := range keys {
		next <- i
	}
	close(next)
	wg.Wait()

	for i, k := range keys {
		e := m.at(k)
		want := e.BodyCRC
		e.BodyCRC, e.BodyFields = 0, 0
		switch b := &bodies[i]; {
		case !b.ok:
			if b.err != nil {
				st.unreadable = append(st.unreadable, bodySidePath(dir, k))
			}
			st.missing++
			if st.missingSet == nil {
				st.missingSet = map[string]bool{}
			}
			st.missingSet[k] = true
			if st.missingCRC == nil {
				st.missingCRC = map[string]uint32{}
			}
			st.missingCRC[k] = want
			if len(st.missingKeys) < 3 {
				st.missingKeys = append(st.missingKeys, k)
			}
		default:
			e.setBodyFields(&b.fields)
			if b.crc == want {
				st.restored++
			} else {
				st.newer++
			}
		}
		m.set(k, e)
	}
	noteEnrichBodiesToRewrite(st.missingSet)
	return st
}
