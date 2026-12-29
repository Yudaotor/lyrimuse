package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
)

// 主缓存从盘上读进来:逐条解码、逐条装成紧凑条目(enrichpacked.go),整份文件和整份解开的条目都不同时留在内存里。

// errEnrichCacheCorrupt 文件读到了、内容解不开(半份、坏 JSON、不是一个对象)。跟读不出来(权限、I/O)分开:
// 前者要把原文件挪到旁边,后者不动它。
var errEnrichCacheCorrupt = errors.New("enrich cache is not readable JSON")

// fileErrReader 记住底层读文件出的错,免得 I/O 错误被当成内容坏了。
type fileErrReader struct {
	f   *os.File
	err error
}

func (r *fileErrReader) Read(p []byte) (int, error) {
	n, err := r.f.Read(p)
	if err != nil && err != io.EOF {
		r.err = err
	}
	return n, err
}

// readEnrichCacheFile 读主缓存。解不开时报 errEnrichCacheCorrupt,一条都不交回。
func readEnrichCacheFile(path string) (enrichMap, error) {
	f, err := os.Open(path)
	if err != nil {
		return enrichMap{}, err
	}
	defer f.Close()
	r := &fileErrReader{f: f}
	m, err := decodeEnrichCache(r)
	if r.err != nil {
		return enrichMap{}, r.err
	}
	if err != nil {
		return enrichMap{}, fmt.Errorf("%w: %w", errEnrichCacheCorrupt, err)
	}
	return m, nil
}

// decodeEnrichCache 跟 json.Unmarshal 进一个 map 的结果一样:同名键后一条算数,末尾多出东西算坏。`null` 也算坏:
// 引擎从不写它,按空库收下会被下一次保存盖掉。
func decodeEnrichCache(r io.Reader) (enrichMap, error) {
	dec := json.NewDecoder(r)
	if t, err := dec.Token(); err != nil {
		return enrichMap{}, err
	} else if t != json.Delim('{') {
		return enrichMap{}, fmt.Errorf("expected an object, got %v", t)
	}
	m := newEnrichMap(0)
	in := newLoadIntern()
	var raw json.RawMessage
	for dec.More() {
		t, err := dec.Token()
		if err != nil {
			return enrichMap{}, err
		}
		key, ok := t.(string)
		if !ok {
			return enrichMap{}, fmt.Errorf("expected a key, got %v", t)
		}
		raw = raw[:0]
		if err := dec.Decode(&raw); err != nil {
			return enrichMap{}, err
		}
		var e enrichEntry
		if err := e.UnmarshalJSON(raw); err != nil {
			return enrichMap{}, err
		}
		in.entry(&e)
		p := packEntry(&e)
		p.asked = in.askedOf(p.asked)
		m.m[key] = p
	}
	if _, err := dec.Token(); err != nil {
		return enrichMap{}, err
	}
	if _, err := dec.Token(); err != io.EOF {
		return enrichMap{}, errors.New("unexpected data after the cache object")
	}
	return m, nil
}

// loadIntern 读主缓存期间把重复的字符串、清单合成一份:封面地址、专辑名、歌手名、查过的源在条目之间大量重复。
// 只在这一趟里用,读完就丢。合并之后几条条目共用同一个切片,成立的前提跟快照一样:条目里的切片存进缓存之后不原地改;
// 切片的容量等于长度,往后面接会另起一份。
type loadIntern struct {
	strs  map[string]string
	lists map[string][]string
	asked map[string]*packedAsked
	key   []byte
}

func newLoadIntern() *loadIntern {
	return &loadIntern{strs: map[string]string{}, lists: map[string][]string{}, asked: map[string]*packedAsked{}}
}

func (in *loadIntern) str(ps ...*string) {
	for _, p := range ps {
		if *p == "" {
			continue
		}
		if s, ok := in.strs[*p]; ok {
			*p = s
		} else {
			in.strs[*p] = *p
		}
	}
}

func (in *loadIntern) list(ps ...*[]string) {
	for _, p := range ps {
		if len(*p) == 0 {
			continue
		}
		in.key = in.key[:0]
		for _, s := range *p {
			in.key = append(append(in.key, s...), 0)
		}
		if l, ok := in.lists[string(in.key)]; ok {
			*p = l
			continue
		}
		l := make([]string, len(*p))
		for i, s := range *p {
			in.str(&s)
			l[i] = s
		}
		in.lists[string(in.key)] = l
		*p = l
	}
}

func (in *loadIntern) entry(e *enrichEntry) {
	in.str(&e.CoverURL, &e.CoverAlbum, &e.CoverSource, &e.AccentColor, &e.MotionCoverURL, &e.MotionPreviewURL, &e.MotionCoverSources,
		&e.QQAlbumMid, &e.QQSingerMid, &e.LyricsSource, &e.PlainLyricsSource, &e.LyricsOrigin, &e.LyricsTrLang, &e.LyricsTrSource,
		&e.TranslationLang, &e.SongLanguage, &e.CanonicalArtist)
	in.list(&e.LyricsSourcesSeen, &e.LyricsSourcesResponded, &e.LyricsSourcesSkipped, &e.LyricsSourcesEnabled, &e.LyricsSongwriters,
		&e.ISRCs, &e.Players)
	in.decision(e.LyricsDecision)
	if e.LyricsDecisionApplied != e.LyricsDecision {
		in.decision(e.LyricsDecisionApplied)
	}
}

func (in *loadIntern) decision(d *lyricsDecision) {
	if d == nil {
		return
	}
	in.str(&d.Path, &d.QueryArtist, &d.QueryTitle, &d.QueryAlbum, &d.Winner, &d.WinnerArtist, &d.RetryMethod, &d.ReusedFrom)
	in.list(&d.SourcesResponded, &d.SourcesSkipped, &d.BorrowsOff)
}

func (in *loadIntern) askedOf(a *packedAsked) *packedAsked {
	if a == nil {
		return nil
	}
	k := strings.Join(a.LyricsSourcesEnabled, "\x00") + "\x01" + strings.Join(a.LyricsSourcesSkipped, "\x00")
	if s, ok := in.asked[k]; ok {
		return s
	}
	in.asked[k] = a
	return a
}
