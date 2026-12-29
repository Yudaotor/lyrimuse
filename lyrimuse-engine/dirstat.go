package main

import (
	"cmp"
	"encoding/binary"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"syscall"
	"time"
	"unsafe"
)

// 列目录并带上每个文件的大小和修改时间。getattrlistbulk 一次系统调用交回几百项,不用每个文件再 lstat 一次;歌词文件夹
// 几万个文件、启动时导入导出各列一遍,逐个 lstat 要两三秒 CPU。见 15 章决策 223。

// dirFile 一项目录列表。只给 fs.FileInfo 里列目录用得上的几项,Sys 恒为 nil。
type dirFile struct {
	name string
	size int64
	mod  int64 // Unix 纳秒
	mode fs.FileMode
}

func (f *dirFile) Name() string       { return f.name }
func (f *dirFile) Size() int64        { return f.size }
func (f *dirFile) Mode() fs.FileMode  { return f.mode }
func (f *dirFile) ModTime() time.Time { return time.Unix(0, f.mod) }
func (f *dirFile) IsDir() bool        { return f.mode.IsDir() }
func (f *dirFile) Sys() any           { return nil }

const (
	sysGetattrlistbulk = 461 // SYS_getattrlistbulk

	attrCmnName          = 0x00000001
	attrCmnObjType       = 0x00000008
	attrCmnModTime       = 0x00000400
	attrCmnError         = 0x20000000
	attrCmnReturnedAttrs = 0x80000000
	attrFileDataLength   = 0x00000200

	attrTypeRegular = 1 // VREG
	attrTypeDir     = 2 // VDIR

	dirStatBufSize = 256 << 10
)

// errDirStatShape 系统交回的内容跟预期的排法对不上。
var errDirStatShape = errors.New("getattrlistbulk: unexpected record layout")

// readDirFiles dir 里除子目录外的每一项,按名字排序。批量取不成(文件系统不支持、排法对不上)就退回 ReadDir 加逐个 lstat。
func readDirFiles(dir string) ([]fs.FileInfo, error) {
	if out, err := readDirFilesBulk(dir, dirStatBufSize); err == nil {
		return out, nil
	}
	ents, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	out := make([]fs.FileInfo, 0, len(ents))
	for _, e := range ents {
		if e.IsDir() {
			continue
		}
		if info, err := e.Info(); err == nil {
			out = append(out, info)
		}
	}
	return out, nil
}

func readDirFilesBulk(dir string, bufSize int) ([]fs.FileInfo, error) {
	f, err := os.Open(dir)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	attrs := struct {
		count, reserved                 uint16
		common, vol, dir, file, forkAtt uint32
	}{count: 5, common: attrCmnReturnedAttrs | attrCmnError | attrCmnName | attrCmnObjType | attrCmnModTime, file: attrFileDataLength}
	buf := make([]byte, bufSize)
	var out []fs.FileInfo
	for {
		n, _, errno := syscall.Syscall6(sysGetattrlistbulk, f.Fd(), uintptr(unsafe.Pointer(&attrs)),
			uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)), 0, 0)
		if errno == syscall.EINTR {
			continue
		}
		if errno != 0 {
			return nil, errno
		}
		if n == 0 {
			break
		}
		rest := buf
		for range n {
			if len(rest) < 4 {
				return nil, errDirStatShape
			}
			size := int(binary.LittleEndian.Uint32(rest))
			if size < 4 || size > len(rest) {
				return nil, errDirStatShape
			}
			name, info, ok := parseDirStat(rest[:size])
			if !ok {
				return nil, errDirStatShape
			}
			rest = rest[size:]
			if info == nil { // 符号链接这类、或者这一项的属性没取全:照常 lstat
				st, err := os.Lstat(filepath.Join(dir, name))
				if err != nil {
					continue
				}
				out = append(out, st)
			} else if !info.IsDir() {
				out = append(out, info)
			}
		}
	}
	slices.SortFunc(out, func(a, b fs.FileInfo) int { return cmp.Compare(a.Name(), b.Name()) })
	return out, nil
}

// parseDirStat 解一项。排法:总长、returned_attrs(五个 uint32)、然后是真的交回了的各项,先后同常量表,ERROR 在 NAME 之前。
// info 为 nil 表示只有名字可用;ok 为 false 表示连名字都没解出来。
func parseDirStat(rec []byte) (name string, info *dirFile, ok bool) {
	u32 := func(at int) uint32 {
		if at+4 > len(rec) {
			ok = false
			return 0
		}
		return binary.LittleEndian.Uint32(rec[at:])
	}
	ok = true
	common, file := u32(4), u32(16)
	at := 24
	failed := false
	if common&attrCmnError != 0 {
		failed = u32(at) != 0
		at += 4
	}
	if common&attrCmnName == 0 {
		return "", nil, false
	}
	from, n := at+int(int32(u32(at))), int(u32(at+4))
	at += 8
	if !ok || from < 0 || n < 2 || from+n > len(rec) {
		return "", nil, false
	}
	name = string(rec[from : from+n-1]) // 长度含结尾的 NUL
	if failed || common&attrCmnObjType == 0 || common&attrCmnModTime == 0 {
		return name, nil, ok
	}
	kind := u32(at)
	sec := int64(uint64(u32(at+4)) | uint64(u32(at+8))<<32)
	nsec := int64(uint64(u32(at+12)) | uint64(u32(at+16))<<32)
	at += 20
	f := &dirFile{name: name, mod: sec*int64(time.Second) + nsec}
	switch {
	case kind == attrTypeDir:
		f.mode = fs.ModeDir
	case kind == attrTypeRegular && file&attrFileDataLength != 0:
		f.size = int64(uint64(u32(at)) | uint64(u32(at+4))<<32)
	default:
		return name, nil, ok
	}
	return name, f, ok
}
