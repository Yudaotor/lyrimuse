package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"testing"
)

func TestWriteJSONWithMapMatchesMarshal(t *testing.T) {
	for _, m := range []map[string]lyricsFileStamp{
		{},
		{"b <&> \"引号\".lrc": {Size: 1, ModNs: 2, CRC: 3}},
		{"b.lrc": {Size: 1}, "a\u2028.lrc": {}, "é.lrc": {CRC: 9}, `"files":{}`: {Size: 5}},
	} {
		whole := lyricsFileStateFile{Dir: `/x/"files":{}`, Files: m, WordFormats: []string{"yrc"}}
		want, err := json.Marshal(whole)
		if err != nil {
			t.Fatal(err)
		}
		head := whole
		head.Files = map[string]lyricsFileStamp{}
		var got bytes.Buffer
		if err := writeJSONWithMap(&got, head, "files", m); err != nil || got.String() != string(want) {
			t.Errorf("要跟整份编的一样(err=%v):\n%s\n%s", err, got.String(), want)
		}
		if err := writeJSONWithMap(&got, head, "nothing", m); err == nil {
			t.Error("没有这一项时要报错")
		}
	}
}

// 边编边写的原子写:写到一半报错时原来的文件原样留着,也不留临时文件。
func TestWriteFileAtomicFromKeepsOldOnError(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "x.json")
	if err := os.WriteFile(path, []byte("old"), 0o600); err != nil {
		t.Fatal(err)
	}
	broken := errors.New("broken")
	if err := writeFileAtomicFrom(path, func(w io.Writer) error {
		if _, err := w.Write(make([]byte, 200<<10)); err != nil {
			return err
		}
		return broken
	}); !errors.Is(err, broken) {
		t.Errorf("要把错误交回去: %v", err)
	}
	if b, _ := os.ReadFile(path); string(b) != "old" {
		t.Error("原来的文件不能动")
	}
	if files, _ := os.ReadDir(dir); len(files) != 1 {
		t.Errorf("不该留临时文件: %v", files)
	}
	if err := writeFileAtomicFrom(path, func(w io.Writer) error { _, err := io.WriteString(w, "new"); return err }); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(path); string(b) != "new" {
		t.Errorf("写成了要换上新内容: %q", b)
	}
}
