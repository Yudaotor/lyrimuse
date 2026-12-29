package main

import (
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// 批量取到的名字、大小、修改时间跟逐个 lstat 的一样:空文件、长名字、组合字符名字、符号链接、多到要分几次取。
func TestReadDirFilesMatchesLstat(t *testing.T) {
	dir := t.TempDir()
	names := []string{"空.lrc", "a|b|c.lrc", "Beyonce\u0301 - x.lrc", "👾.yrc"}
	for i := range 300 {
		names = append(names, fmt.Sprintf("%03d-%s.lrc", i, "一首名字很长的歌一首名字很长的歌一首名字很长的歌"))
	}
	for i, n := range names {
		p := filepath.Join(dir, n)
		if err := os.WriteFile(p, make([]byte, i*37), 0o644); err != nil {
			t.Fatal(err)
		}
		at := time.Unix(1_700_000_000+int64(i), int64(i)*1_000_003)
		if i%3 == 0 {
			at = time.Unix(-int64(i)-5, 250) // 1970 年以前的时间
		}
		if err := os.Chtimes(p, at, at); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink("a|b|c.lrc", filepath.Join(dir, "link.lrc")); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(dir, "sub.lrc"), 0o755); err != nil {
		t.Fatal(err)
	}
	ents, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	var want []fs.FileInfo
	for _, e := range ents {
		if e.IsDir() {
			continue
		}
		info, err := os.Lstat(filepath.Join(dir, e.Name()))
		if err != nil {
			t.Fatal(err)
		}
		want = append(want, info)
	}
	for _, size := range []int{4 << 10, dirStatBufSize} {
		got, err := readDirFilesBulk(dir, size)
		if err != nil {
			t.Fatal(err)
		}
		if len(got) != len(want) || len(got) != len(names)+1 {
			t.Fatalf("缓冲 %d:取到 %d 项,lstat 有 %d 项", size, len(got), len(want))
		}
		for i := range want {
			g, w := got[i], want[i]
			if g.Name() != w.Name() || g.Size() != w.Size() || !g.ModTime().Equal(w.ModTime()) || g.IsDir() {
				t.Errorf("缓冲 %d 第 %d 项:%q %d %v,lstat 是 %q %d %v", size, i, g.Name(), g.Size(), g.ModTime(), w.Name(), w.Size(), w.ModTime())
			}
		}
	}
	if _, err := readDirFiles(filepath.Join(dir, "没有")); err == nil {
		t.Error("目录不存在要报错")
	}
}

// 解不通的记录不能越界,也不能当成一项正常文件。
func TestParseDirStatRejectsTruncatedRecords(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "x.lrc"), []byte("abc"), 0o644); err != nil {
		t.Fatal(err)
	}
	for n := range 64 {
		if name, info, ok := parseDirStat(make([]byte, n)); ok || info != nil {
			t.Errorf("%d 个零字节解出了 %q %v", n, name, info)
		}
	}
}
