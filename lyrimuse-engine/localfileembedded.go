package main

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"io"
	"math"
	"os"
	"strings"
	"unicode/utf16"
	"unicode/utf8"
)

// 正在放的文件自己标签里的歌词:同目录没有同名 .lrc 时的退路(见 localFileLyrics)。写成 LRC(带时间标签)的优先 ——
// 不少中文歌曲文件把整份 LRC 塞在歌词字段里;没有才交不带时间的那份,由调用方当纯文本兜底(localFileLyricsFor)。
// 同一遍顺带取注释(网易云下载的文件在这里写曲目身份,见 neteasefilekey.go)。按扩展名认格式:
//   - MP3:开头的 ID3v2(v2.2 / v2.3 / v2.4)。SYLT 逐行带时间,换成 LRC;USLT;TXXX 里描述叫 LYRICS /
//     UNSYNCEDLYRICS / USLT 的(有的工具把歌词写成这种自定义帧)。注释是 COMM。v2.2 的三字母帧 SLT / ULT / TXX / COM
//     帧体布局相同,按 id3v22FrameIDs 换成四字母名同样处理(见 09 章决策 369)。
//   - AIFF / WAV:块里嵌着的那份 ID3v2(`ID3 ` / `id3 ` 块),同 MP3。
//   - FLAC:VORBIS_COMMENT 块;OGG / Opus:第二个包(Vorbis 的注释头、OpusTags)。都是 LYRICS / UNSYNCEDLYRICS 这类键,
//     注释是 COMMENT / DESCRIPTION。
//   - M4A / MP4:moov › udta › meta › ilst › ©lyr 的 data,注释是 ©cmt。
// 歌手(第一位)也在同一遍里取:ID3 的 TPE1(v2.2 是 TP1)、ARTIST 键、©ART。只给播放器报空歌手时补身份用(anyListenQueueRow.upcoming)。
// 歌名、专辑(TIT2 / TALB,v2.2 是 TT2 / TAL;TITLE / ALBUM 键;©nam / ©alb)照 music-metadata 的解法另取一份,给 any-listen 预测它
// 开播时解析出的歌名专辑用(anyListenParsedName)。

// localFileEmbeddedMaxTagBytes:标签区大过这个就不读(多半塞了大图,歌词帧不会这么大)。
const localFileEmbeddedMaxTagBytes = 16 << 20

// localFileEmbeddedMaxBlocks:FLAC 元数据块、MP4 顶层原子、AIFF / WAV 块最多看几个。坏文件的块头连着是 0 时每块只前进
// 4 / 8 字节,不设上限就逐块读到文件尾;正常文件远到不了。见 02 章决策 260。
const localFileEmbeddedMaxBlocks = 4096

// flacMaxMetadataBlocks:FLAC 元数据块最多看几块(同 App 侧 LocalAudioFileArtwork.maxFLACBlocks)。
const flacMaxMetadataBlocks = 128

// localFileTags:一个文件标签区里读到的歌词(带时间的优先)和各条注释。
type localFileTags struct {
	lyrics    string
	hasLyrics bool
	comments  []string
	artist    string
	// artistLatin1:ID3 编码 0 的歌手栏带高位字节时,原字节按 Latin-1 解出来的样子(App 读标签走的 AudioToolbox 就是这样解的,
	// any-listen 补歌手按它对齐,见 anyListenTagArtist);别的情况为空。
	artistLatin1 string
	// title、album:歌名、专辑两栏照 music-metadata(any-listen 解析标签用的库)的解法读出的原样:ID3 编码 0 按 Latin-1,
	// 别的按帧标的编码,几个值取第一个;Vorbis 注释、MP4 按 UTF-8。
	title, album string
	// nameUndecodable:这两栏里有按标的编码解不开的字节(UTF-8 帧、Vorbis、MP4 里不是合法 UTF-8),music-metadata 解出来的样子
	// 猜不准。
	nameUndecodable bool
}

// localFileEmbeddedLyrics 按扩展名读文件标签里的歌词(带时间的优先);认不出的格式、没有能用的为 false。
func localFileEmbeddedLyrics(path string) (string, bool) {
	t := readLocalFileTags(path)
	return t.lyrics, t.hasLyrics
}

// readLocalFileTags 按扩展名读一遍文件的标签区,歌词和注释一起取;认不出的格式、读不了、不是普通文件为零值。
// 只开普通文件:FIFO、设备文件扩展名照样可能是 .mp3,os.Open 会一直阻塞。
func readLocalFileTags(path string) localFileTags {
	ext := strings.ToLower(strings.TrimPrefix(fileExt(path), "."))
	switch ext {
	case "mp3", "flac", "ogg", "oga", "opus", "m4a", "m4b", "mp4", "aif", "aiff", "aifc", "wav", "wave":
	default:
		return localFileTags{}
	}
	if st, err := os.Stat(path); err != nil || !st.Mode().IsRegular() {
		return localFileTags{}
	}
	f, err := os.Open(path)
	if err != nil {
		noteFileErr("read", path, err)
		return localFileTags{}
	}
	defer f.Close()
	switch ext {
	case "mp3":
		return id3TagsAt(f)
	case "flac":
		return flacTags(f)
	case "ogg", "oga", "opus":
		return oggTags(f)
	case "m4a", "m4b", "mp4":
		return mp4Tags(f)
	default:
		return chunkedID3Tags(f, ext == "wav" || ext == "wave")
	}
}

// id3TagsAt:从读写位置开始是一份 ID3v2 标签(10 字节头 + 标签区)时读里面的歌词和注释。
func id3TagsAt(r io.Reader) localFileTags {
	header := make([]byte, 10)
	if _, err := io.ReadFull(r, header); err != nil || !bytes.HasPrefix(header, []byte("ID3")) {
		return localFileTags{}
	}
	size := syncsafeInt(header[6:10])
	if size <= 0 || size > localFileEmbeddedMaxTagBytes {
		return localFileTags{}
	}
	tag := make([]byte, size)
	if _, err := io.ReadFull(r, tag); err != nil {
		return localFileTags{}
	}
	return tagsFromID3(header, tag)
}

// chunkedID3Tags:AIFF(FORM,块长大端)/ WAV(RIFF,块长小端)里 `ID3 ` / `id3 ` 块装着的 ID3v2。
func chunkedID3Tags(f io.ReadSeeker, riff bool) localFileTags {
	head := make([]byte, 12)
	if _, err := io.ReadFull(f, head); err != nil {
		return localFileTags{}
	}
	if riff && (string(head[:4]) != "RIFF" || string(head[8:12]) != "WAVE") {
		return localFileTags{}
	}
	if !riff && (string(head[:4]) != "FORM" || (string(head[8:12]) != "AIFF" && string(head[8:12]) != "AIFC")) {
		return localFileTags{}
	}
	for i := 0; i < localFileEmbeddedMaxBlocks; i++ {
		ch := make([]byte, 8)
		if _, err := io.ReadFull(f, ch); err != nil {
			return localFileTags{}
		}
		var size uint32
		if riff {
			size = binary.LittleEndian.Uint32(ch[4:8])
		} else {
			size = binary.BigEndian.Uint32(ch[4:8])
		}
		if id := string(ch[:4]); id == "ID3 " || id == "id3 " {
			if size > localFileEmbeddedMaxTagBytes {
				return localFileTags{}
			}
			return id3TagsAt(io.LimitReader(f, int64(size)))
		}
		if _, err := f.Seek(int64(size)+int64(size&1), io.SeekCurrent); err != nil {
			return localFileTags{}
		}
	}
	return localFileTags{}
}

// flacTags:FLAC 元数据块里的 VORBIS_COMMENT(类型 4);图片之类的块跳过。遇到类型 127(非法)、不在第一块的 STREAMINFO
// (类型 0)或看满 flacMaxMetadataBlocks 块就停。
func flacTags(f io.ReadSeeker) localFileTags {
	magic := make([]byte, 4)
	if _, err := io.ReadFull(f, magic); err != nil || string(magic) != "fLaC" {
		return localFileTags{}
	}
	for i := 0; i < flacMaxMetadataBlocks; i++ {
		bh := make([]byte, 4)
		if _, err := io.ReadFull(f, bh); err != nil {
			return localFileTags{}
		}
		last, kind := bh[0]&0x80 != 0, bh[0]&0x7F
		if kind == 127 || kind == 0 && i > 0 {
			return localFileTags{}
		}
		size := int(bh[1])<<16 | int(bh[2])<<8 | int(bh[3])
		if kind == 4 {
			body := make([]byte, size)
			if _, err := io.ReadFull(f, body); err != nil {
				return localFileTags{}
			}
			return tagsFromVorbisComment(body)
		}
		if last {
			return localFileTags{}
		}
		if _, err := f.Seek(int64(size), io.SeekCurrent); err != nil {
			return localFileTags{}
		}
	}
	return localFileTags{}
}

// oggTags:OGG 第一个逻辑流的第二个包(Vorbis 注释头 `\x03vorbis`、Opus 的 `OpusTags`)。包可能跨页,按分段表拼。
func oggTags(f io.Reader) localFileTags {
	var packets [][]byte
	var cur []byte
	read := 0
	for len(packets) < 2 {
		h := make([]byte, 27)
		if _, err := io.ReadFull(f, h); err != nil || string(h[:4]) != "OggS" {
			return localFileTags{}
		}
		segs := make([]byte, h[26])
		if _, err := io.ReadFull(f, segs); err != nil {
			return localFileTags{}
		}
		total := 0
		for _, s := range segs {
			total += int(s)
		}
		data := make([]byte, total)
		if _, err := io.ReadFull(f, data); err != nil {
			return localFileTags{}
		}
		if read += 27 + len(segs) + total; read > localFileEmbeddedMaxTagBytes {
			return localFileTags{}
		}
		off := 0
		for _, s := range segs {
			cur = append(cur, data[off:off+int(s)]...)
			off += int(s)
			if s < 255 {
				packets = append(packets, cur)
				cur = nil
			}
		}
	}
	p := packets[1]
	switch {
	case bytes.HasPrefix(p, []byte("\x03vorbis")):
		return tagsFromVorbisComment(p[7:])
	case bytes.HasPrefix(p, []byte("OpusTags")):
		return tagsFromVorbisComment(p[8:])
	}
	return localFileTags{}
}

// tagsFromVorbisComment:厂商串 + 若干条「键=值」(长度都是小端 32 位)。键不分大小写,歌词认 LYRICS / UNSYNCEDLYRICS /
// UNSYNCED LYRICS,注释认 COMMENT / DESCRIPTION。纯函数,单测覆盖。
func tagsFromVorbisComment(b []byte) localFileTags {
	next := func() ([]byte, bool) {
		if len(b) < 4 {
			return nil, false
		}
		n := int(binary.LittleEndian.Uint32(b[:4]))
		if n < 0 || n > len(b)-4 {
			return nil, false
		}
		v := b[4 : 4+n]
		b = b[4+n:]
		return v, true
	}
	var out localFileTags
	if _, ok := next(); !ok {
		return out
	}
	if len(b) < 4 {
		return out
	}
	count := int(binary.LittleEndian.Uint32(b[:4]))
	b = b[4:]
	var timed, plain string
	for i := 0; i < count; i++ {
		c, ok := next()
		if !ok {
			break
		}
		key, value, found := bytes.Cut(c, []byte("="))
		if !found {
			continue
		}
		if strings.EqualFold(string(key), "TITLE") || strings.EqualFold(string(key), "ALBUM") {
			dst := &out.title
			if strings.EqualFold(string(key), "ALBUM") {
				dst = &out.album
			}
			if !utf8.Valid(value) {
				out.nameUndecodable = true
			} else if *dst == "" {
				*dst = string(value)
			}
			continue
		}
		if out.artist == "" && strings.EqualFold(strings.TrimSpace(string(key)), "ARTIST") {
			if text, ok := decodeLyricBytes(value); ok {
				out.artist = strings.TrimSpace(text)
			}
			continue
		}
		if isCommentTagKey(string(key)) {
			if text, ok := decodeLyricBytes(value); ok && strings.TrimSpace(text) != "" {
				out.comments = append(out.comments, text)
			}
			continue
		}
		if !isLyricsTagKey(string(key)) {
			continue
		}
		text, ok := decodeLyricBytes(value)
		if !ok {
			continue
		}
		if localFileLRCTimestamp.MatchString(text) {
			if timed == "" {
				timed = text
			}
			continue
		}
		if plain == "" && strings.TrimSpace(text) != "" {
			plain = text
		}
	}
	out.lyrics = timed
	if out.lyrics == "" {
		out.lyrics = plain
	}
	out.hasLyrics = out.lyrics != ""
	return out
}

func isCommentTagKey(key string) bool {
	switch strings.ToUpper(strings.TrimSpace(key)) {
	case "COMMENT", "DESCRIPTION":
		return true
	}
	return false
}

func isLyricsTagKey(key string) bool {
	switch strings.ToUpper(strings.TrimSpace(key)) {
	case "LYRICS", "UNSYNCEDLYRICS", "UNSYNCED LYRICS", "USLT":
		return true
	}
	return false
}

// mp4Tags:顶层找 moov(mdat 跳过,moov 在文件末尾也找得到),再顺着 udta › meta › ilst 往下。
func mp4Tags(f io.ReadSeeker) localFileTags {
	for i := 0; i < localFileEmbeddedMaxBlocks; i++ {
		kind, size, err := mp4AtomHeader(f)
		if err != nil {
			return localFileTags{}
		}
		if kind == "moov" {
			if size < 0 {
				// 长度 0:moov 一直到文件末尾,读到末尾为止,同样不超过上限。
				body, err := io.ReadAll(io.LimitReader(f, localFileEmbeddedMaxTagBytes+1))
				if err != nil || len(body) > localFileEmbeddedMaxTagBytes {
					return localFileTags{}
				}
				return tagsFromMP4Moov(body)
			}
			if size > localFileEmbeddedMaxTagBytes {
				return localFileTags{}
			}
			body := make([]byte, size)
			if _, err := io.ReadFull(f, body); err != nil {
				return localFileTags{}
			}
			return tagsFromMP4Moov(body)
		}
		if size < 0 {
			return localFileTags{}
		}
		if _, err := f.Seek(size, io.SeekCurrent); err != nil {
			return localFileTags{}
		}
	}
	return localFileTags{}
}

// mp4AtomHeader:读一个原子头,交回类型和正文长度(去掉头);64 位长度也认,长度 0(到文件末尾)交回 -1。
// 头里写的长度比头本身还短、或 64 位长度超出 int64 的,当坏文件报错 —— 交回的长度只会是 -1 或非负数。
func mp4AtomHeader(r io.Reader) (string, int64, error) {
	h := make([]byte, 8)
	if _, err := io.ReadFull(r, h); err != nil {
		return "", 0, err
	}
	size := int64(binary.BigEndian.Uint32(h[:4]))
	kind := string(h[4:8])
	switch size {
	case 0:
		return kind, -1, nil
	case 1:
		ext := make([]byte, 8)
		if _, err := io.ReadFull(r, ext); err != nil {
			return "", 0, err
		}
		n := binary.BigEndian.Uint64(ext)
		if n < 16 || n > math.MaxInt64 {
			return "", 0, fmt.Errorf("mp4 atom %q has bad 64-bit size %d", kind, n)
		}
		return kind, int64(n) - 16, nil
	}
	if size < 8 {
		return "", 0, fmt.Errorf("mp4 atom %q too short", kind)
	}
	return kind, size - 8, nil
}

// tagsFromMP4Moov:moov 正文里 udta › meta(正文前有 4 字节版本标志)› ilst,歌词是 ©lyr、注释是 ©cmt,各自 › data(正文前
// 8 字节类型与地区)。纯函数,单测覆盖。
func tagsFromMP4Moov(moov []byte) localFileTags {
	var out localFileTags
	ilst := moov
	for _, step := range []struct {
		kind string
		skip int
	}{{"udta", 0}, {"meta", 4}, {"ilst", 0}} {
		body, ok := mp4Child(ilst, step.kind)
		if !ok || len(body) < step.skip {
			return out
		}
		ilst = body[step.skip:]
	}
	raw := func(item string) ([]byte, bool) {
		atom, ok := mp4Child(ilst, item)
		if !ok {
			return nil, false
		}
		data, ok := mp4Child(atom, "data")
		if !ok || len(data) < 8 {
			return nil, false
		}
		return data[8:], true
	}
	text := func(item string) (string, bool) {
		b, ok := raw(item)
		if !ok {
			return "", false
		}
		s, ok := decodeLyricBytes(b)
		return s, ok && strings.TrimSpace(s) != ""
	}
	for _, f := range []struct {
		item string
		dst  *string
	}{{"\xa9nam", &out.title}, {"\xa9alb", &out.album}} {
		if b, ok := raw(f.item); ok {
			if utf8.Valid(b) {
				*f.dst = string(b)
			} else {
				out.nameUndecodable = true
			}
		}
	}
	out.lyrics, out.hasLyrics = text("\xa9lyr")
	if a, ok := text("\xa9ART"); ok {
		out.artist = strings.TrimSpace(a)
	}
	if c, ok := text("\xa9cmt"); ok {
		out.comments = append(out.comments, c)
	}
	return out
}

// mp4Child:在一串原子里找第一个类型对得上的,交回它的正文。
func mp4Child(b []byte, kind string) ([]byte, bool) {
	for len(b) >= 8 {
		size := int(binary.BigEndian.Uint32(b[:4]))
		if size < 8 || size > len(b) {
			return nil, false
		}
		if string(b[4:8]) == kind {
			return b[8:size], true
		}
		b = b[size:]
	}
	return nil, false
}

func fileExt(path string) string {
	if i := strings.LastIndexByte(path, '.'); i >= 0 && !strings.ContainsRune(path[i:], '/') {
		return path[i:]
	}
	return ""
}

// id3v22FrameIDs:v2.2 用到的三字母帧名 → 同布局的 v2.3 / v2.4 帧名。
var id3v22FrameIDs = map[string]string{"SLT": "SYLT", "ULT": "USLT", "TXX": "TXXX", "COM": "COMM", "TP1": "TPE1", "TT2": "TIT2",
	"TAL": "TALB"}

// tagsFromID3:标签头(10 字节)和标签区 → 歌词和注释。纯函数,单测覆盖。
func tagsFromID3(header, tag []byte) localFileTags {
	var out localFileTags
	version, flags := header[3], header[5]
	if version < 2 || version > 4 {
		return out
	}
	if version == 2 && flags&0x40 != 0 {
		// v2.2 的这一位是整个标签压缩过,标准没定压缩算法,读不了。
		return out
	}
	if version < 4 && flags&0x80 != 0 {
		// v2.2 / v2.3 整个标签做过反同步:0xFF 0x00 还原成 0xFF。v2.4 的帧长按反同步后的字节算,只能逐帧还原(下面)。
		tag = bytes.ReplaceAll(tag, []byte{0xFF, 0x00}, []byte{0xFF})
	}
	// 帧头:v2.2 是 3 字节帧名 + 3 字节大端长度,没有帧标志;v2.3 / v2.4 是 4 字节帧名 + 4 字节长度 + 2 字节标志。
	frameHead := 10
	if version == 2 {
		frameHead = 6
	}
	pos := 0
	if flags&0x40 != 0 && len(tag) >= 4 {
		// 扩展头:v2.4 的长度含自己、是同步安全整数;v2.3 的不含那 4 字节。
		if version == 4 {
			pos = syncsafeInt(tag[:4])
		} else {
			pos = int(binary.BigEndian.Uint32(tag[:4])) + 4
		}
	}
	var timed, plain string
	fromSYLT := false
	keep := func(text string) {
		switch {
		case localFileLRCTimestamp.MatchString(text):
			if timed == "" {
				timed = text
			}
		case plain == "" && strings.TrimSpace(text) != "":
			plain = text
		}
	}
	for pos+frameHead <= len(tag) {
		if tag[pos] == 0 {
			break
		}
		var id string
		var size int
		switch version {
		case 2:
			id = id3v22FrameIDs[string(tag[pos:pos+3])]
			size = int(tag[pos+3])<<16 | int(tag[pos+4])<<8 | int(tag[pos+5])
		case 4:
			id = string(tag[pos : pos+4])
			size = id3v24FrameSize(tag, pos)
		default:
			id = string(tag[pos : pos+4])
			size = int(binary.BigEndian.Uint32(tag[pos+4 : pos+8]))
		}
		body := tag[pos+frameHead:]
		if size < 0 || size > len(body) {
			break
		}
		body = body[:size]
		var format byte
		if version > 2 {
			format = tag[pos+9]
		}
		pos += frameHead + size
		// 帧格式标志(同 App 侧 LocalAudioFileArtwork.id3Frames):压缩、加密的不读;分组标识、v2.4 的数据长度指示跳过;
		// v2.4 帧自己或整个标签标了反同步的逐帧还原。见 09 章决策 371。
		if version > 2 {
			if version == 3 {
				if format&0xC0 != 0 {
					continue
				}
				if format&0x20 != 0 && len(body) > 0 {
					body = body[1:]
				}
			} else {
				if format&0x0C != 0 {
					continue
				}
				skip := 0
				if format&0x40 != 0 {
					skip++
				}
				if format&0x01 != 0 {
					skip += 4
				}
				if skip > len(body) {
					continue
				}
				body = body[skip:]
				if format&0x02 != 0 || flags&0x80 != 0 {
					body = bytes.ReplaceAll(body, []byte{0xFF, 0x00}, []byte{0xFF})
				}
			}
		}
		switch id {
		case "TPE1":
			// 编码 + 正文;v2.4 几位之间用结束符隔开,取第一位(单字节编码先按 0 字节截,UTF-16 解完按 \x00 截)。
			if len(body) > 1 && out.artist == "" {
				text := body[1:]
				if body[0] == 0 || body[0] == 3 {
					text, _, _ = bytes.Cut(text, []byte{0})
				}
				if decoded, ok := decodeID3Text(body[0], text); ok {
					first, _, _ := strings.Cut(decoded, "\x00")
					out.artist = strings.TrimSpace(first)
				}
				if body[0] == 0 {
					out.artistLatin1 = latin1HighText(text)
				}
			}
		case "TIT2", "TALB":
			if len(body) > 1 {
				text, ok := musicMetadataID3Text(body[0], body[1:])
				switch {
				case !ok:
					out.nameUndecodable = true
				case id == "TIT2" && out.title == "":
					out.title = text
				case id == "TALB" && out.album == "":
					out.album = text
				}
			}
		case "SYLT":
			// 第一份 SYLT 压过别的歌词帧,排在它前面的也一样。
			if lrc, ok := lrcFromSYLT(body); ok && !fromSYLT {
				timed, fromSYLT = lrc, true
			}
		case "COMM":
			// 同 USLT 的布局:编码 + 语言 + 描述 + 正文。
			if text, ok := textFromUSLT(body); ok && strings.TrimSpace(text) != "" {
				out.comments = append(out.comments, text)
			}
		case "USLT":
			if text, ok := textFromUSLT(body); ok {
				keep(text)
			}
		case "TXXX":
			// 自定义帧:描述是歌词那几个键的当歌词,是 comment / description 的当注释(ffmpeg 这类工具重写标签时注释存成这样)。
			desc, text, ok := textFromTXXX(body)
			switch {
			case !ok:
			case isLyricsTagKey(desc):
				keep(text)
			case isCommentTagKey(desc) && strings.TrimSpace(text) != "":
				out.comments = append(out.comments, text)
			}
		}
	}
	out.lyrics = timed
	if out.lyrics == "" {
		out.lyrics = plain
	}
	out.hasLyrics = out.lyrics != ""
	return out
}

// id3v24FrameSize:v2.4 的帧长按规范是同步安全整数,iTunes 等老写法写的是普通大端整数。两种读法不一样时,看哪种读完正好落在
// 下一个帧头、全 0 的补白或标签区末尾(同 mutagen 的兼容做法),同步安全优先;字节里有最高位的只可能是普通整数。
// 同 App 侧 LocalAudioFileArtwork.v24FrameSize,见 02 章决策 260。纯函数,单测覆盖。
func id3v24FrameSize(tag []byte, pos int) int {
	raw := tag[pos+4 : pos+8]
	plain := int(binary.BigEndian.Uint32(raw))
	for _, b := range raw {
		if b&0x80 != 0 {
			return plain
		}
	}
	safe := syncsafeInt(raw)
	if safe == plain || id3v24FrameLands(tag, pos, safe) || !id3v24FrameLands(tag, pos, plain) {
		return safe
	}
	return plain
}

// id3v24FrameLands:pos 处的帧按 size 读完落在下一个帧头、全 0 的补白或标签区末尾。
func id3v24FrameLands(tag []byte, pos, size int) bool {
	end := pos + 10 + size
	switch {
	case end == len(tag):
		return true
	case end > len(tag):
		return false
	case end+10 <= len(tag) && isID3v24FrameHeader(tag[end:end+10], len(tag)-end-10):
		return true
	}
	for _, b := range tag[end:] {
		if b != 0 {
			return false
		}
	}
	return true
}

// isID3v24FrameHeader:像一个帧头:ID 是四个大写字母或数字、打头的是字母,帧长按两种读法至少有一种不超出剩下的 room 字节。
func isID3v24FrameHeader(head []byte, room int) bool {
	if head[0] < 'A' || head[0] > 'Z' {
		return false
	}
	for _, b := range head[:4] {
		if !(b >= 'A' && b <= 'Z' || b >= '0' && b <= '9') {
			return false
		}
	}
	return syncsafeInt(head[4:8]) <= room || int(binary.BigEndian.Uint32(head[4:8])) <= room
}

func syncsafeInt(b []byte) int {
	return int(b[0]&0x7F)<<21 | int(b[1]&0x7F)<<14 | int(b[2]&0x7F)<<7 | int(b[3]&0x7F)
}

// textFromUSLT:编码(1) + 语言(3) + 描述(以编码对应的结束符收尾) + 正文。
func textFromUSLT(body []byte) (string, bool) {
	if len(body) < 4 {
		return "", false
	}
	enc := body[0]
	_, rest, ok := splitID3Terminated(enc, body[4:])
	if !ok {
		return "", false
	}
	return decodeID3Text(enc, rest)
}

// textFromTXXX 取 TXXX 帧的描述和正文。帧正文是编码(1) + 描述(以编码对应的结束符收尾) + 正文。
func textFromTXXX(body []byte) (desc, text string, ok bool) {
	if len(body) < 2 {
		return "", "", false
	}
	enc := body[0]
	descRaw, rest, ok := splitID3Terminated(enc, body[1:])
	if !ok {
		return "", "", false
	}
	if desc, ok = decodeID3Text(enc, descRaw); !ok {
		return "", "", false
	}
	if text, ok = decodeID3Text(enc, rest); !ok {
		return "", "", false
	}
	return desc, text, true
}

// lrcFromSYLT:编码(1) + 语言(3) + 时间格式(1,2 = 毫秒) + 内容类型(1) + 描述 + 若干组(文字 + 结束符 + 4 字节时间)。
func lrcFromSYLT(body []byte) (string, bool) {
	if len(body) < 6 || body[4] != 2 {
		return "", false
	}
	enc := body[0]
	_, rest, ok := splitID3Terminated(enc, body[6:])
	if !ok {
		return "", false
	}
	var raws [][]byte
	var times []uint32
	for len(rest) > 0 {
		raw, after, ok := splitID3Terminated(enc, rest)
		if !ok || len(after) < 4 {
			break
		}
		raws = append(raws, raw)
		times = append(times, binary.BigEndian.Uint32(after[:4]))
		rest = after[4:]
	}
	texts := decodeSYLTTexts(enc, raws)
	var b strings.Builder
	lines := 0
	for i, text := range texts {
		if text == nil {
			continue
		}
		ms := times[i]
		line := strings.TrimSpace(strings.TrimLeft(*text, "\n"))
		fmt.Fprintf(&b, "[%02d:%02d.%02d]%s\n", ms/60000, ms/1000%60, ms%1000/10, line)
		lines++
	}
	return b.String(), lines > 0
}

// decodeSYLTTexts:SYLT 各行的文字,解不出的为 nil。Latin-1 / UTF-8 档整帧一起交给 decodeLyricBytes:它按坏行拼起来认编码,
// 一行韩文只有几个音节、单看一行认不出 EUC-KR(looksLikeEUCKR 要 eucKRMinSyllables 个)。行里的换行换成空格,拼起来按换行
// 拆回去;拆出来行数对不上、或有的行转不了,退回一行一行解。见 09 章决策 366。
func decodeSYLTTexts(enc byte, raws [][]byte) []*string {
	out := make([]*string, len(raws))
	if enc == 0 || enc == 3 {
		cleaned := make([][]byte, len(raws))
		for i, raw := range raws {
			cleaned[i] = bytes.ReplaceAll(bytes.TrimRight(raw, "\x00"), []byte("\n"), []byte(" "))
		}
		if text, ok := decodeLyricBytes(bytes.Join(cleaned, []byte("\n"))); ok {
			if parts := strings.Split(text, "\n"); len(parts) == len(raws) {
				for i := range parts {
					out[i] = &parts[i]
				}
				return out
			}
		}
	}
	for i, raw := range raws {
		if text, ok := decodeID3Text(enc, raw); ok {
			out[i] = &text
		}
	}
	return out
}

// splitID3Terminated:按编码找结束符(Latin-1 / UTF-8 一个 0,UTF-16 两个 0 且对齐),交回结束符之前和之后。
func splitID3Terminated(enc byte, b []byte) (head, rest []byte, ok bool) {
	if enc == 1 || enc == 2 {
		for i := 0; i+1 < len(b); i += 2 {
			if b[i] == 0 && b[i+1] == 0 {
				return b[:i], b[i+2:], true
			}
		}
		return nil, nil, false
	}
	i := bytes.IndexByte(b, 0)
	if i < 0 {
		return b, nil, true
	}
	return b[:i], b[i+1:], true
}

// musicMetadataID3Text:ID3 文本帧的正文照 music-metadata 解:编码 0 按 Latin-1(每个字节就是那个码位),1 / 2 按 UTF-16,
// 3 按 UTF-8(不合法为 false);几个值(0 字节隔开)取第一个。
func musicMetadataID3Text(enc byte, b []byte) (string, bool) {
	switch enc {
	case 0:
		first, _, _ := bytes.Cut(b, []byte{0})
		rs := make([]rune, len(first))
		for i, c := range first {
			rs[i] = rune(c)
		}
		return string(rs), true
	case 3:
		first, _, _ := bytes.Cut(b, []byte{0})
		if !utf8.Valid(first) {
			return "", false
		}
		return string(first), true
	case 1, 2:
		decoded, ok := decodeID3Text(enc, b)
		if !ok {
			return "", false
		}
		first, _, _ := strings.Cut(decoded, "\x00")
		return first, true
	}
	return "", false
}

// latin1HighText:b 按 Latin-1 解出来的字串(去掉首尾空白);没有高位字节时为空。
func latin1HighText(b []byte) string {
	if bytes.IndexFunc(b, func(r rune) bool { return r >= 0x80 }) < 0 {
		return ""
	}
	rs := make([]rune, len(b))
	for i, c := range b {
		rs[i] = rune(c)
	}
	return strings.TrimSpace(string(rs))
}

// decodeID3Text:0 = 标为 Latin-1 —— 中文 MP3 常把 GBK 字节写在这一档,交给 decodeLyricBytes(合法 UTF-8 原样、别的按
// GB18030 转;纯 ASCII 两种解法一样);1 = 带 BOM 的 UTF-16;2 = UTF-16BE;3 = UTF-8。
func decodeID3Text(enc byte, b []byte) (string, bool) {
	switch enc {
	case 0, 3:
		return decodeLyricBytes(bytes.TrimRight(b, "\x00"))
	case 1, 2:
		big := enc == 2
		if len(b) >= 2 && b[0] == 0xFF && b[1] == 0xFE {
			big, b = false, b[2:]
		} else if len(b) >= 2 && b[0] == 0xFE && b[1] == 0xFF {
			big, b = true, b[2:]
		}
		units := make([]uint16, 0, len(b)/2)
		for i := 0; i+1 < len(b); i += 2 {
			if big {
				units = append(units, uint16(b[i])<<8|uint16(b[i+1]))
			} else {
				units = append(units, uint16(b[i+1])<<8|uint16(b[i]))
			}
		}
		return strings.TrimRight(string(utf16.Decode(units)), "\x00"), true
	}
	return "", false
}
