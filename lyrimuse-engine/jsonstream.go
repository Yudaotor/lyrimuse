package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"slices"
)

// 几万项的表逐项编解码:整张表交给 encoding/json 的话,编的时候要一块比成品还大的缓冲,解的时候要整张表留着。

// writeJSONMap 把 m 写成 JSON 对象,字节跟 json.Marshal(m) 一样(键按字节序)。m 不能是 nil。
func writeJSONMap[V any](w io.Writer, m map[string]V) error {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	slices.Sort(keys)
	var buf []byte
	for i, k := range keys {
		name, err := json.Marshal(k)
		if err != nil {
			return err
		}
		value, err := json.Marshal(m[k])
		if err != nil {
			return err
		}
		sep := byte(',')
		if i == 0 {
			sep = '{'
		}
		buf = append(append(append(append(buf[:0], sep), name...), ':'), value...)
		if _, err := w.Write(buf); err != nil {
			return err
		}
	}
	end := "}"
	if len(keys) == 0 {
		end = "{}"
	}
	_, err := io.WriteString(w, end)
	return err
}

// writeJSONWithMap 写 head 编出来的 JSON,里面 field 那一项换成 m;head 里那一项要留空(`{}`)。字节跟把 m 放回去再
// json.Marshal 一样。
func writeJSONWithMap[V any](w io.Writer, head any, field string, m map[string]V) error {
	raw, err := json.Marshal(head)
	if err != nil {
		return err
	}
	mark := []byte(`"` + field + `":`)
	before, after, ok := bytes.Cut(raw, append(mark, "{}"...))
	if !ok {
		return fmt.Errorf("no empty %s in %T", field, head)
	}
	if _, err := w.Write(append(before[:len(before):len(before)], mark...)); err != nil {
		return err
	}
	if err := writeJSONMap(w, m); err != nil {
		return err
	}
	_, err = w.Write(after)
	return err
}
