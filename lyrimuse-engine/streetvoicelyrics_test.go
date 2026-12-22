package main

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// streetVoiceLyricsDB:streetVoiceTestDB 那份库加上歌词列;lyrics 按曲目 id。
func streetVoiceLyricsDB(t *testing.T, songs []streetVoiceTestSong, lyrics map[string]string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "streetvoice_13.sqlite")
	streetVoiceTestDB(t, path, songs)
	var b strings.Builder
	b.WriteString("ALTER TABLE ZMANAGEDPLAYABLEITEM ADD COLUMN ZLYRICS VARCHAR;\n")
	for id, text := range lyrics {
		b.WriteString("UPDATE ZMANAGEDPLAYABLEITEM SET ZLYRICS = '" + strings.ReplaceAll(text, "'", "''") + "' WHERE ZID = " + id + ";\n")
	}
	cmd := exec.Command("/usr/bin/sqlite3", path)
	cmd.Stdin = strings.NewReader(".dbconfig no_ckpt_on_close on\n" + b.String())
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("sqlite3: %v %s", err, out)
	}
	withStreetVoiceDB(t, path)
	return path
}

func TestStreetVoiceLocalLyrics(t *testing.T) {
	song := func(pk int, id, name string) streetVoiceTestSong {
		return streetVoiceTestSong{pk: pk, user: 1, id: id, name: name, length: "243", nick: "Rain 雨庭", username: "rain"}
	}
	const text = "〔忘忧歌〕\n词曲 / 某人\n\n第一句歌词\n第二句歌词\n第三句歌词"
	path := streetVoiceLyricsDB(t, []streetVoiceTestSong{song(2, "1", "忘忧歌 [Away from Sorrow]"), song(3, "2", "带时间的"), song(4, "3", "没填"),
		song(5, "4", "占位"), song(6, "5", "空白"), song(7, "6", "只有歌名"), song(8, "7", "同名"), song(9, "8", "同名"), song(10, "9", "太长"), song(11, "10", "只有职员表")},
		map[string]string{
			"1": strings.ReplaceAll(text, "\n", "\r\n"), "2": "[00:04.38]第一句\n[00:12.23]第二句\n[00:20.00]第三句", "4": "undefined", "5": " \n ", "6": "只有歌名",
			"10": "演唱 Vocalist｜某人\n词曲 Composer & Lyricist｜某人\n制作 Producers｜某人\n编曲 Arranger｜某人\n混音 Mixing Engineer｜某人",
			"7":  text, "8": text, "9": strings.Repeat("很长的一行\n", 12000),
		})
	before := streetVoiceDirState(t, filepath.Dir(path))
	if got, timed := streetVoiceLyricsText("第一句\r\n第二句\r第三句", "歌名"); got != "第一句\n第二句\n第三句" || timed {
		t.Errorf("换行要收成 \\n,得到 %q", got)
	}

	r, ok := streetVoiceLocalLyricsFor("Rain 雨庭", "忘忧歌 [Away from Sorrow]", 0)
	if !ok || !r.plainOnly || r.lyr != text || r.srcDur != 243 || !r.identityFromLocalClient || r.matchArtist != "Rain 雨庭" {
		t.Fatalf("应读到纯文本、换行收成 \\n,得到 %+v %v", r, ok)
	}
	if r, ok := streetVoiceLocalLyricsFor("Rain 雨庭", "带时间的", 243.2); !ok || r.plainOnly || !isTimedLRC(r.lyr) {
		t.Fatalf("LRC 应当带时间轴的词交,得到 %+v %v", r, ok)
	}
	for name, c := range map[string]struct {
		artist, title string
		secs          float64
	}{
		"歌词列为空":         {"Rain 雨庭", "没填", 0},
		"存的是 undefined": {"Rain 雨庭", "占位", 0},
		"只有空白":          {"Rain 雨庭", "空白", 0},
		"只有歌名那一行":       {"Rain 雨庭", "只有歌名", 0},
		"只有职员表":         {"Rain 雨庭", "只有职员表", 0},
		"同名两首认不出":       {"Rain 雨庭", "同名", 0},
		"超过长度上限":        {"Rain 雨庭", "太长", 0},
		"歌手对不上":         {"别人", "忘忧歌 [Away from Sorrow]", 0},
		"时长明显不是这一条":     {"Rain 雨庭", "忘忧歌 [Away from Sorrow]", 120},
	} {
		if r, ok := streetVoiceLocalLyricsFor(c.artist, c.title, c.secs); ok {
			t.Errorf("%s:不该交歌词,得到 %+v", name, r)
		}
	}
	for k, v := range before {
		if after := streetVoiceDirState(t, filepath.Dir(path)); after[k] != v {
			t.Fatalf("原库 %s 被改动", k)
		}
	}

	// 不是在用街声放也认(补空扫描、重新匹配时就是这样),没有别家带时间轴的词时收成纯文本。
	p := streetVoiceLocalProvider{desc: lyricProviders().descriptor(streetVoiceLocalLyricsSource)}
	got := p.Resolve(context.Background(), ProviderQuery{}, RoundEnv{identityArtist: "Rain 雨庭", identityTitle: "忘忧歌 [Away from Sorrow]"}.grantedTo(p.desc))
	scored := rankLyricSourceResults("Rain 雨庭", "忘忧歌 [Away from Sorrow]", "", 0, map[string]lyricSourceResult{streetVoiceLocalLyricsSource: got})
	if lyrics, source := autoPlainTextFallback(scored, "", plainTextQuery{artist: "Rain 雨庭", title: "忘忧歌 [Away from Sorrow]"}); lyrics != text || source != streetVoiceLocalLyricsSource {
		t.Errorf("应收成纯文本,得到 %q %q", source, lyrics)
	}
}

// 库里没有歌词列、库不存在:没有歌词,不影响时长和曲目 id。
func TestStreetVoiceLyricsMissingColumnOrDB(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "streetvoice_13.sqlite")
	streetVoiceTestDB(t, path, streetVoiceTestSongs[:2])
	withStreetVoiceDB(t, path)
	if s, ok := streetVoicePlayingSong("阿肆", "“世界上的另一个我”"); !ok || s.lengthSecs() != 238 || s.lyrics != "" {
		t.Fatalf("没有歌词列时曲目和时长照样要读到:%+v %v", s, ok)
	}
	if r, ok := streetVoiceLocalLyricsFor("阿肆", "“世界上的另一个我”", 238); ok {
		t.Fatalf("没有歌词列:不交,得到 %+v", r)
	}
	if err := os.RemoveAll(dir); err != nil {
		t.Fatal(err)
	}
	withStreetVoiceDB(t, path)
	if r, ok := streetVoiceLocalLyricsFor("阿肆", "“世界上的另一个我”", 238); ok {
		t.Fatalf("库不存在:不交,得到 %+v", r)
	}
}
