package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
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
		m.set(key, e)
	}
	if _, err := dec.Token(); err != nil {
		return enrichMap{}, err
	}
	if _, err := dec.Token(); err != io.EOF {
		return enrichMap{}, errors.New("unexpected data after the cache object")
	}
	return m, nil
}
