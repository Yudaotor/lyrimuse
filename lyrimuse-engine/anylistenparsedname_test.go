package main

import (
	"encoding/binary"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"unicode/utf16"
)

// 乱码判据跟它装好的那份实现逐条相同(样例用 node 跑它 app.asar 里的 isLikelyGarbage 得出)。
func TestAnyListenLikelyGarbageMatchesItsImplementation(t *testing.T) {
	raw, err := os.ReadFile(filepath.Join("testdata", "anylisten", "likely-garbage.json"))
	if err != nil {
		t.Fatal(err)
	}
	var doc struct {
		Cases []struct {
			Text    string `json:"text"`
			Garbage bool   `json:"garbage"`
		} `json:"cases"`
	}
	if err := json.Unmarshal(raw, &doc); err != nil || len(doc.Cases) < 20 {
		t.Fatalf("样例: %v %d", err, len(doc.Cases))
	}
	for _, c := range doc.Cases {
		if got := anyListenLikelyGarbage(c.Text); got != c.Garbage {
			t.Errorf("%+q: got %v, 它的实现 %v", c.Text, got, c.Garbage)
		}
	}
}

func anyListenFLAC(t *testing.T, dir, name string, fields ...string) string {
	t.Helper()
	body := vorbisComment(fields...)
	data := append([]byte("fLaC"), append([]byte{0x84, byte(len(body) >> 16), byte(len(body) >> 8), byte(len(body))}, body...)...)
	p := filepath.Join(dir, name)
	if err := os.WriteFile(p, data, 0o644); err != nil {
		t.Fatal(err)
	}
	return p
}

// 歌名、专辑照 music-metadata 读:ID3 编码 0 按 Latin-1、UTF-16 / UTF-8 帧按标的编码、几个值取第一个;Vorbis、MP4 按 UTF-8,
// 不合法的标成解不准。
func TestLocalFileTagsReadNameLikeMusicMetadata(t *testing.T) {
	utf16le := func(s string) []byte {
		out := []byte{0xFF, 0xFE}
		for _, u := range utf16.Encode([]rune(s)) {
			out = binary.LittleEndian.AppendUint16(out, u)
		}
		return out
	}
	gbk := []byte{0xD6, 0xDC, 0xBD, 0xDC, 0xC2, 0xD7}
	gbkLatin1 := string([]rune{0xD6, 0xDC, 0xBD, 0xDC, 0xC2, 0xD7})
	tag := id3Tag(4, id3Frame(4, "TIT2", append([]byte{3}, "Song A\x00Song B"...)),
		id3Frame(4, "TALB", append([]byte{1}, utf16le("专辑甲")...)), id3Frame(4, "TPE1", append([]byte{0}, gbk...)))
	got := tagsFromID3(tag[:10], tag[10:])
	if got.title != "Song A" || got.album != "专辑甲" || got.nameUndecodable {
		t.Errorf("v2.4 UTF-8 几个值取第一个、UTF-16 照解: %+v", got)
	}
	latin := id3Tag(3, id3Frame(3, "TIT2", append([]byte{0}, gbk...)), id3Frame(3, "TALB", append([]byte{0}, "Alb"...)))
	got = tagsFromID3(latin[:10], latin[10:])
	if got.title != gbkLatin1 || got.album != "Alb" {
		t.Errorf("编码 0 按 Latin-1 原样(不还原 GBK): %+q %+q", got.title, got.album)
	}
	bad := id3Tag(3, id3Frame(3, "TIT2", append([]byte{3}, gbk...)))
	if got = tagsFromID3(bad[:10], bad[10:]); !got.nameUndecodable {
		t.Errorf("UTF-8 帧里不是合法 UTF-8:解不准, %+v", got)
	}
	dir := t.TempDir()
	if got = readLocalFileTags(anyListenFLAC(t, dir, "v.flac", "title=RB AL4", "ALBUM=Lyrimuse测试 专辑", "TITLE=别的")); got.title != "RB AL4" ||
		got.album != "Lyrimuse测试 专辑" || got.nameUndecodable {
		t.Errorf("Vorbis 键不分大小写、同一个键取第一个: %+v", got)
	}
	if got = readLocalFileTags(anyListenFLAC(t, dir, "g.flac", "TITLE="+string(gbk))); !got.nameUndecodable {
		t.Errorf("Vorbis 里不是合法 UTF-8:解不准, %+v", got)
	}
	atom := func(kind string, body ...[]byte) []byte {
		var b []byte
		for _, x := range body {
			b = append(b, x...)
		}
		return append(append(binary.BigEndian.AppendUint32(nil, uint32(8+len(b))), kind...), b...)
	}
	data := func(s string) []byte { return atom("data", []byte{0, 0, 0, 1, 0, 0, 0, 0}, []byte(s)) }
	moov := atom("moov", atom("udta", atom("meta", []byte{0, 0, 0, 0},
		atom("ilst", atom("\xa9nam", data("M4A 歌")), atom("\xa9alb", data("M4A 专辑"))))))
	if got = tagsFromMP4Moov(moov[8:]); got.title != "M4A 歌" || got.album != "M4A 专辑" {
		t.Errorf("MP4 的 ©nam / ©alb: %+v", got)
	}
}

// any-listen 开播时解析出的歌名专辑:去首尾空白(含 BOM)、像乱码的按没有算(专辑也不要)、没有歌名用去掉扩展名的文件名;
// 解不准、WAV、不认的格式不猜。
func TestAnyListenParsedName(t *testing.T) {
	gbkLatin1 := string([]rune{0xD6, 0xDC, 0xBD, 0xDC, 0xC2, 0xD7})
	bom := string(rune(0xFEFF))
	check := func(path string, tags localFileTags, title, album string, known bool) {
		t.Helper()
		gt, ga, gk := anyListenParsedName(path, tags)
		if gt != title || ga != album || gk != known {
			t.Errorf("%s %+v: got %q %q %v, want %q %q %v", path, tags, gt, ga, gk, title, album, known)
		}
	}
	check("/m/rb al4 file.flac", localFileTags{title: " RB AL4" + bom + " ", album: "\tA "}, "RB AL4", "A", true)
	check("/m/rb al4 file.flac", localFileTags{album: "A"}, "rb al4 file", "A", true)
	check("/m/x.y.mp3", localFileTags{title: gbkLatin1, album: "A"}, "x.y", "", true)
	check("/m/.hidden", localFileTags{}, "", "", false)
	check("/m/a.m4a", localFileTags{title: "T", nameUndecodable: true}, "", "", false)
	check("/m/a.wav", localFileTags{title: "T"}, "", "", false)
	check("/m/a.ape", localFileTags{title: "T"}, "", "", false)
	for path, want := range map[string]string{"/m/a.": "a", "/m/file..flac": "file.", "/m/.flac": ".flac", "/m/..flac": ".", "/m/noext": "noext"} {
		if got := nodeBaseName(path); got != want {
			t.Errorf("nodeBaseName(%q) = %q, want %q", path, got, want)
		}
	}
}

// 待播里还没解析过的本机文件(歌名是文件名、没有专辑):换成它开播时解析出的歌名专辑,预取存的键跟开播时报的那份对得上;
// 解析过的照队列那条,解不准的不换。随机逐首过时同一套。见 02 章决策 334。
func TestAnyListenUnparsedUpcomingUsesParsedTags(t *testing.T) {
	dir := t.TempDir()
	const artist = "Lyrimuse测试 甲"
	named := anyListenFLAC(t, dir, "rb al4 file.flac", "TITLE=RB AL4", "ARTIST="+artist, "ALBUM=Lyrimuse测试 专辑")
	same := anyListenFLAC(t, dir, "RB AL2.flac", "TITLE=RB AL2", "ARTIST="+artist, "ALBUM=Lyrimuse测试 专辑")
	untitled := anyListenFLAC(t, dir, "无题.flac", "ARTIST="+artist, "ALBUM=Lyrimuse测试 专辑")
	parsed := anyListenFLAC(t, dir, "parsed.flac", "TITLE=Tag Title", "ARTIST="+artist, "ALBUM=Tag Album")
	undecodable := anyListenFLAC(t, dir, "bad.flac", "TITLE=\xd6\xdc", "ARTIST="+artist)
	withSinger := anyListenFLAC(t, dir, "rb al5 file.flac", "TITLE=RB AL5", "ARTIST="+artist, "ALBUM=Lyrimuse测试 专辑")
	rows := []anyListenTestRow{
		{name: "在放", singer: "某人"},
		{name: "rb al4 file", local: true, path: named, unparsed: true},
		{name: "RB AL2", local: true, path: same, unparsed: true},
		{name: "无题", local: true, path: untitled, unparsed: true},
		{name: "Row Title", singer: artist, album: "Row Album", local: true, path: parsed},
		{name: "bad", local: true, path: undecodable, unparsed: true},
		{name: "rb al5 file", singer: artist, local: true, path: withSinger, unparsed: true},
	}
	withAnyListenQueue(t, rows, 0, "-", "list")
	ups, ok := anyListenUpcoming("某人", "在放", 6)
	if !ok || len(ups) != 6 {
		t.Fatalf("待播: ok=%v %+v", ok, ups)
	}
	want := []string{
		enrichKey(artist, "RB AL4", "Lyrimuse测试 专辑"),
		enrichKey(artist, "RB AL2", "Lyrimuse测试 专辑"),
		enrichKey(artist, "无题", "Lyrimuse测试 专辑"),
		enrichKey(artist, "Row Title", "Row Album"),
		enrichKey(artist, "bad", ""),
		enrichKey(artist, "RB AL5", "Lyrimuse测试 专辑"),
	}
	for i, u := range ups {
		if got := enrichKey(u.artist, u.title, u.album); got != want[i] {
			t.Errorf("第 %d 首: 键 %q, 开播时报的是 %q", i+1, got, want[i])
		}
	}

	withEnrichCache(t, map[string]enrichEntry{})
	rowsQ, _, okQ := anyListenReadQueue(t.Context())
	if !okQ {
		t.Fatal("读队列")
	}
	reads := 1
	c, okC := rowsQ[1].shuffleCandidate(&reads)
	if !okC || enrichKey(c.artist, c.title, c.album) != want[0] || c.path != named {
		t.Errorf("随机逐首过时同一套: %+v ok=%v", c, okC)
	}
}
