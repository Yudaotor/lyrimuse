package main

import (
	"bytes"
	"encoding/json"
	"hash/crc32"
	"math"
	"os"
	"sync"
	"syscall"
	"unicode/utf8"
)

// 正文小文件(enrichBody 那份 JSON)的快速读法:文件读进复用的缓冲区,六块正文解到另一块复用的缓冲区里,不经 encoding/json。
// 只认引擎自己写出的那种形状;有任何一点不一样(没见过的键、少见的转义、非法 UTF-8、多出来的内容)就整份交给
// json.Unmarshal,结果以它为准。

// bodyFileBuf 解一份小文件用的缓冲区。fields 指进 text,下一次用之前有效。
type bodyFileBuf struct {
	raw, text []byte
	fields    [bodyFieldCount][]byte
	crc       uint32
}

var bodyFileBufs = sync.Pool{New: func() any {
	return &bodyFileBuf{raw: make([]byte, 64<<10), text: make([]byte, 0, 64<<10)}
}}

// bodyFileBufKeep 缓冲区超过这么大就不放回池里。
const bodyFileBufKeep = 1 << 20

func (b *bodyFileBuf) release() {
	if cap(b.raw) <= bodyFileBufKeep && cap(b.text) <= bodyFileBufKeep {
		bodyFileBufs.Put(b)
	}
}

// read 把 path 整个读进 b.raw,返回读到的内容(下一次用之前有效)。
func (b *bodyFileBuf) read(path string) ([]byte, error) {
	fd, err := syscall.Open(path, syscall.O_RDONLY|syscall.O_CLOEXEC, 0)
	if err != nil {
		if err == syscall.EINTR {
			return os.ReadFile(path)
		}
		return nil, &os.PathError{Op: "open", Path: path, Err: err}
	}
	defer syscall.Close(fd)
	n := 0
	for {
		if n == len(b.raw) {
			b.raw = append(b.raw, make([]byte, len(b.raw))...)
		}
		m, err := syscall.Read(fd, b.raw[n:])
		if err == syscall.EINTR {
			continue
		}
		if err != nil {
			return nil, &os.PathError{Op: "read", Path: path, Err: err}
		}
		if m == 0 {
			return b.raw[:n], nil
		}
		n += m
	}
}

var bodyFileKeys = [bodyFieldCount]string{"lyrics", "lyrics_tr", "lyrics_roma", "lyrics_yrc", "plain_lyrics", "lyrics_bg"}

// decode 解 data,自洽(校验值对得上内容)才返回 true,结果在 b.fields / b.crc。
func (b *bodyFileBuf) decode(data []byte) bool {
	if !b.decodeFast(data) {
		var body enrichBody
		if json.Unmarshal(data, &body) != nil {
			return false
		}
		b.crc = body.CRC
		b.text = b.text[:0]
		for i, s := range body.fields() {
			from := len(b.text)
			b.text = append(b.text, s...)
			b.fields[i] = b.text[from:len(b.text):len(b.text)]
		}
		// append 可能换过底层数组:前面几块仍指着旧数组,内容不变。
	}
	return b.crc != 0 && b.contentCRC() == b.crc
}

func (b *bodyFileBuf) contentCRC() uint32 {
	var pieces [bodyFieldCount]crcPiece
	for f, s := range b.fields {
		pieces[f] = crcPiece{crc: crc32.Update(0, crc32.IEEETable, s), n: len(s)}
	}
	return bodyCRCOfPieces(&pieces)
}

func (b *bodyFileBuf) decodeFast(data []byte) bool {
	// 解出来的内容不会比原文长;先留够,各块才都指在同一个数组里。
	if cap(b.text) < len(data) {
		b.text = make([]byte, 0, len(data)+len(data)/4)
	}
	b.text, b.crc, b.fields = b.text[:0], 0, [bodyFieldCount][]byte{}
	i := 0
	if len(data) == 0 || data[0] != '{' {
		return false
	}
	for i = 1; ; {
		if i >= len(data) || data[i] != '"' {
			return false
		}
		end := bytes.IndexByte(data[i+1:], '"')
		if end < 0 {
			return false
		}
		key := data[i+1 : i+1+end]
		i += end + 2
		if i+1 >= len(data) || data[i] != ':' {
			return false
		}
		i++
		if string(key) == "crc" {
			v, digits := uint64(0), 0
			for i < len(data) && data[i] >= '0' && data[i] <= '9' && digits < 11 {
				v = v*10 + uint64(data[i]-'0')
				i++
				digits++
			}
			if digits == 0 || v > math.MaxUint32 || (digits > 1 && data[i-digits] == '0') {
				return false
			}
			b.crc = uint32(v)
		} else {
			f := -1
			for k, name := range bodyFileKeys {
				if string(key) == name {
					f = k
				}
			}
			if f < 0 || data[i] != '"' {
				return false
			}
			from := len(b.text)
			next, ok := b.str(data, i+1)
			if !ok {
				return false
			}
			i = next
			b.fields[f] = b.text[from:len(b.text):len(b.text)]
		}
		if i >= len(data) {
			return false
		}
		if data[i] == '}' {
			return i+1 == len(data) && utf8.Valid(b.text)
		}
		if data[i] != ',' {
			return false
		}
		i++
	}
}

// str 把 data[i:] 开头的 JSON 字符串(开头的引号已经过了)解出来接在 b.text 后面,返回收尾引号之后的下标。
func (b *bodyFileBuf) str(data []byte, i int) (int, bool) {
	from := i
	for i < len(data) {
		c := data[i]
		if c != '"' && c != '\\' && c >= ' ' {
			i++
			continue
		}
		b.text = append(b.text, data[from:i]...)
		if c == '"' {
			return i + 1, true
		}
		if c != '\\' || i+1 >= len(data) {
			return 0, false
		}
		switch data[i+1] {
		case 'n':
			c = '\n'
		case 't':
			c = '\t'
		case 'r':
			c = '\r'
		case '"', '\\', '/':
			c = data[i+1]
		case 'u':
			if i+6 > len(data) {
				return 0, false
			}
			r := rune(0)
			for _, h := range data[i+2 : i+6] {
				d := bytes.IndexByte([]byte("0123456789abcdef"), h)
				if d < 0 {
					return 0, false
				}
				r = r<<4 | rune(d)
			}
			if r >= 0xD800 && r < 0xE000 { // 代理对交给 encoding/json
				return 0, false
			}
			b.text = utf8.AppendRune(b.text, r)
			i += 6
			from = i
			continue
		default:
			return 0, false
		}
		b.text = append(b.text, c)
		i += 2
		from = i
	}
	return 0, false
}

// parseEnrichBody 解一份正文小文件的内容,自洽才返回。
func parseEnrichBody(data []byte) *enrichBody {
	b := bodyFileBufs.Get().(*bodyFileBuf)
	defer b.release()
	if !b.decode(data) {
		return nil
	}
	return b.body()
}

func (b *bodyFileBuf) body() *enrichBody {
	return &enrichBody{CRC: b.crc, Lyrics: string(b.fields[bodyFieldLyrics]), LyricsTr: string(b.fields[bodyFieldTr]),
		LyricsRoma: string(b.fields[bodyFieldRoma]), LyricsYRC: string(b.fields[bodyFieldYRC]),
		PlainLyrics: string(b.fields[bodyFieldPlain]), LyricsBG: string(b.fields[bodyFieldBG])}
}

// readEnrichBodyChecked 读一份正文小文件,自洽才返回(不存在、解不开、校验值对不上内容都是 nil);
// 另外交回「文件在、却读不出来」的 I/O 错误(不存在、内容坏了都不算)。
func readEnrichBodyChecked(path string) (*enrichBody, error) {
	b := bodyFileBufs.Get().(*bodyFileBuf)
	defer b.release()
	ok, err := b.load(path)
	if !ok {
		return nil, err
	}
	return b.body(), nil
}

// load 读 path 并解进 b。返回值的意思同 readEnrichBodyChecked。
func (b *bodyFileBuf) load(path string) (bool, error) {
	data, err := b.read(path)
	if err != nil {
		if os.IsNotExist(err) {
			return false, nil
		}
		return false, err
	}
	return b.decode(data), nil
}
