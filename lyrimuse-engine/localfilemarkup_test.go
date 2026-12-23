package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// 文件标签里放着 TTML 时按 TTML 解析成带时间轴的歌词(逐字、译文、背景人声都带上),认不出的 XML / JSON 不当歌词。
// 见 09 章决策 533。

const embeddedTTML = `<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Word">
<head><metadata><ttm:agent type="person" xml:id="v1"/></metadata></head>
<body dur="0:20.000"><div begin="0:01.000" end="0:20.000">
<p begin="0:01.000" end="0:03.000" ttm:agent="v1"><span begin="0:01.000" end="0:01.500">First</span> <span begin="0:01.500" end="0:03.000">line</span><span ttm:role="x-translation" xml:lang="zh-Hans">第一句</span></p>
<p begin="0:05.200" end="0:07.000" ttm:agent="v1"><span begin="0:05.200" end="0:06.000">Second</span> <span begin="0:06.000" end="0:07.000">line</span></p>
<p begin="0:09.000" end="0:11.000" ttm:agent="v1"><span begin="0:09.000" end="0:10.000">Third</span> <span begin="0:10.000" end="0:11.000">line</span></p>
</div></body></tt>`

const embeddedUntimedTTML = `<tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="None"><body><div><p>First line</p><p>Second line</p><p>Third line</p></div></body></tt>`

// playEmbedded:当作 reAMP 正在放 audio 这个文件,交回引擎给歌词检索的那份候选。
func playEmbedded(t *testing.T, audio string) (lyricSourceResult, bool) {
	t.Helper()
	t.Cleanup(func() { noteLocalFileCurrentTrack("", "", "", ""); setNativeLyricSourcesForPlayer("") })
	noteLocalFileCurrentTrack(reampBundleID, "A", "Song", audio)
	setNativeLyricSourcesForPlayer(reampBundleID)
	return localFileLyricsFor("A", "Song", 20, "")
}

func mp3WithUSLT(t *testing.T, texts ...string) string {
	t.Helper()
	var frames [][]byte
	for _, s := range texts {
		frames = append(frames, id3Frame(3, "USLT", usltBody(3, []byte(s))))
	}
	return writeTemp(t, "Song.mp3", append(id3Tag(3, frames...), 0xFF, 0xFB))
}

func TestLocalFileLyricsEmbeddedTTML(t *testing.T) {
	audio := mp3WithUSLT(t, embeddedTTML)
	r, ok := playEmbedded(t, audio)
	if !ok || r.plainOnly || !strings.HasPrefix(r.lyr, "[00:01.00]") || !strings.Contains(r.lyr, "First line\n") || strings.Contains(r.lyr, "<") {
		t.Fatalf("内嵌 TTML 解析成逐行:得到 %+v ok=%v", r, ok)
	}
	if !strings.Contains(r.yrc, "First") || !strings.Contains(r.tr, "第一句") {
		t.Errorf("逐字和译文带上:yrc=%q tr=%q", r.yrc, r.tr)
	}
	if !localFileLyricsAvailable(reampBundleID, "A", "Song") {
		t.Error("内嵌 TTML 带时间轴,算有本地歌词")
	}
	if tags := readLocalFileTags(audio); !tags.hasLyrics || tags.lyrics != embeddedTTML {
		t.Errorf("标签照原样交(写回按它判文件里有没有歌词):%q", tags.lyrics)
	}
}

func TestLocalFileLyricsEmbeddedUntimedTTML(t *testing.T) {
	r, ok := playEmbedded(t, mp3WithUSLT(t, embeddedUntimedTTML))
	if !ok || !r.plainOnly || r.lyr != "First line\nSecond line\nThird line" {
		t.Fatalf("不带时间的 TTML 取正文当纯文本:得到 %+v ok=%v", r, ok)
	}
	if localFileLyricsAvailable(reampBundleID, "A", "Song") {
		t.Error("不带时间的不算有本地歌词")
	}
}

func TestLocalFileLyricsEmbeddedMarkupIsNotLyrics(t *testing.T) {
	for name, text := range map[string]string{
		"截断的 TTML":  embeddedTTML[:len(embeddedTTML)/2],
		"别的 XML":    `<?xml version="1.0"?><lyrics><line>First</line><line>Second</line><line>Third</line></lyrics>`,
		"没有声明的 XML": "<lyrics>\n<line>First</line>\n<line>Second</line>\n</lyrics>",
		"JSON 对象":   "{\n  \"syncedLyrics\": null,\n  \"lines\": [\"a\", \"b\"]\n}",
		"JSON 数组":   `[{"t": 1000, "text": "First"}, {"t": 2000, "text": "Second"}]`,
	} {
		if r, ok := playEmbedded(t, mp3WithUSLT(t, text)); ok {
			t.Errorf("%s:不当歌词,得到 %+v", name, r)
		}
	}
	// 网易云的 LRC 开头几行署名是一行一个 JSON 对象,整份仍是带时间轴的歌词。
	netease := "{\"t\":0,\"c\":[{\"tx\":\"作词: \"},{\"tx\":\"A\"}]}\n[00:01.00]First\n[00:05.00]Second"
	if r, ok := playEmbedded(t, mp3WithUSLT(t, netease)); !ok || r.plainOnly || r.lyr != netease {
		t.Errorf("开头带 JSON 署名行的 LRC 照旧:得到 %+v ok=%v", r, ok)
	}
	// 只是带尖括号、方括号、花括号的普通歌词照旧。
	for _, text := range []string{"<3 you\nI love you\nsecond", "[Verse 1]\nFirst\nSecond", "{intro}\nFirst\nSecond", "[1]\nFirst"} {
		if r, ok := playEmbedded(t, mp3WithUSLT(t, text)); !ok || !r.plainOnly || r.lyr != text {
			t.Errorf("%q 照旧当纯文本:得到 %+v ok=%v", text, r, ok)
		}
	}
}

// 标签里有几份时:带时间的(LRC、TTML 都算)最前,然后是普通文字,认不出的标记语言只在没有别的时交。
func TestEmbeddedLyricsMarkupOrder(t *testing.T) {
	junk := `{"a": 1}`
	for _, c := range []struct {
		texts []string
		want  string
	}{
		{[]string{"普通文字", embeddedTTML}, embeddedTTML}, {[]string{embeddedTTML, "普通文字"}, embeddedTTML},
		{[]string{junk, "普通文字"}, "普通文字"}, {[]string{"普通文字", junk}, "普通文字"},
		{[]string{junk, embeddedLRC}, embeddedLRC}, {[]string{embeddedLRC, embeddedTTML}, embeddedLRC}, {[]string{junk}, junk},
		{[]string{embeddedUntimedTTML, "普通文字"}, embeddedUntimedTTML},
	} {
		tag := id3Tag(3)
		var frames [][]byte
		fields := []string{}
		for _, s := range c.texts {
			frames = append(frames, id3Frame(3, "USLT", usltBody(3, []byte(s))))
			fields = append(fields, "LYRICS="+s)
		}
		tag = id3Tag(3, frames...)
		if got, _ := embeddedLyricsFromID3(tag[:10], tag[10:]); got != c.want {
			t.Errorf("ID3 %.20q:得到 %.40q", c.texts, got)
		}
		if got := tagsFromVorbisComment(vorbisComment(fields...)).lyrics; got != c.want {
			t.Errorf("Vorbis %.20q:得到 %.40q", c.texts, got)
		}
	}
}

// 真的音频文件(ffmpeg 造的 MP3 / FLAC / M4A / Opus),标签里各放一份 TTML。没有 ffmpeg 就跳过。
func TestLocalFileLyricsEmbeddedTTMLRealFiles(t *testing.T) {
	ffmpeg, err := exec.LookPath("ffmpeg")
	if err != nil {
		t.Skip("no ffmpeg")
	}
	dir := t.TempDir()
	for _, name := range []string{"Song.mp3", "Song.flac", "Song.m4a", "Song.opus"} {
		audio := filepath.Join(dir, name)
		out, err := exec.Command(ffmpeg, "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=1", "-ac", "2",
			"-metadata", "title=Song", "-metadata", "artist=A", "-metadata", "lyrics="+embeddedTTML, audio).CombinedOutput()
		if err != nil {
			t.Logf("%s: ffmpeg cannot write it here: %v %s", name, err, out)
			continue
		}
		if st, err := os.Stat(audio); err != nil || st.Size() == 0 {
			t.Fatalf("%s: %v", name, err)
		}
		r, ok := playEmbedded(t, audio)
		if !ok || r.plainOnly || !strings.Contains(r.lyr, "[00:05.20]") || r.yrc == "" || strings.Contains(r.lyr, "<") {
			t.Errorf("%s:得到 %+v ok=%v", name, r, ok)
		}
	}
}

// 手动导入同一条规矩:认不出的 XML / JSON 报认不出,不当纯文本歌词。
func TestImportLyricsRejectsUnknownMarkup(t *testing.T) {
	for _, text := range []string{`<?xml version="1.0"?><lyrics><line>First</line></lyrics>`, `{"plainLyrics": "First"}`} {
		if res := parseImportedLyrics([]importLyricsFile{{Name: "a.txt", Data: []byte(text)}}, ""); res.Error != "unrecognized" || res.Candidate != nil {
			t.Errorf("%s:得到 %+v", text, res)
		}
	}
	if res := parseImportedLyrics([]importLyricsFile{{Name: "a.txt", Data: []byte("[Verse 1]\nFirst\nSecond")}}, ""); res.Candidate == nil || !res.Candidate.PlainTextOnly {
		t.Errorf("普通文字照旧:%+v", res)
	}
}
