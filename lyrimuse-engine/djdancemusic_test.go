package main

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"
)

// QQ 对没有填词的 DJ 舞曲回的占位句,跟「没有填词的纯音乐」一样判成纯音乐;真歌词里提到 DJ 舞曲、口白占位句不算。

const qqDanceMusicPlaceholder = "[00:00:00]此歌曲为没有填词的DJ舞曲，请您欣赏"

func TestDanceMusicPlaceholderIsInstrumental(t *testing.T) {
	for _, c := range []struct {
		name, lrc string
		want      bool
	}{
		{"QQ 原句", qqDanceMusicPlaceholder, true},
		{"不带时间戳、小写、中间有空格、句号收尾", "此歌曲为没有填词的 dj 舞曲, 请您欣赏。", true},
		{"没有「请您欣赏」", "[00:00:00]此歌曲为没有填词的DJ舞曲", true},
		{"请欣赏", "[00:00.00]此歌曲为没有填词的DJ舞曲，请欣赏", true},
		{"没有「此歌曲为」", "[00:00.00]没有填词的DJ舞曲，请您欣赏", true},
		{"繁体", "[00:00:00]此歌曲為沒有填詞的DJ舞曲，請您欣賞", true},
		{"全角字母", "[00:00:00]此歌曲为没有填词的ＤＪ舞曲，请您欣赏", true},
		{"夹着署名行", "[00:00.00] 作曲 : 甲\n[00:01.00] 编曲 : 乙\n[00:05.00]此歌曲为没有填词的DJ舞曲，请您欣赏", true},

		{"整份只有一句提到 DJ 舞曲的歌词", "[00:01.00]DJ舞曲放起来", false},
		{"只有「DJ舞曲」四个字", "[00:01.00]DJ舞曲", false},
		{"句子里带着整段占位文案", "[00:01.00]他说此歌曲为没有填词的DJ舞曲，请您欣赏完再走", false},
		{"真歌词里提到 DJ 舞曲", "[00:01.00]DJ舞曲放起来\n[00:05.00]没有填词的DJ舞曲陪我到天亮\n[00:09.00]全场一起跳", false},
		{"占位句加一句真歌词", qqDanceMusicPlaceholder + "\n[00:10.00]这里有一句真的歌词", false},
		{"口白占位句", "[00:00:00]此歌曲为没有填词的口白，请您欣赏", false},
	} {
		if got := isInstrumentalPlaceholderLyric(c.lrc); got != c.want {
			t.Errorf("%s: isInstrumentalPlaceholderLyric = %v, want %v", c.name, got, c.want)
		}
	}
}

// QQ 整行接口答这一句时,结论是「纯音乐」,不是「这首没词」;口白那句照旧算没词。
func TestQQDanceMusicPlaceholderAnswersInstrumental(t *testing.T) {
	for lyric, want := range map[string]bool{
		qqDanceMusicPlaceholder: true,
		"[00:00:00]此歌曲为没有填词的口白，请您欣赏": false,
	} {
		body, err := json.Marshal(map[string]any{"retcode": 0, "code": 0, "lyric": lyric})
		if err != nil {
			t.Fatal(err)
		}
		withQQFake(t, func(target string) (int, string) {
			if strings.HasSuffix(target, "/lyric/fcgi-bin/fcg_query_lyric_new.fcg") {
				return http.StatusOK, string(body)
			}
			return http.StatusNotFound, ""
		})
		res, reached := resolveQQLyric(qqRoundCtx(), "m1")
		if !reached || res.instrumental != want || res.trackFoundNoLyrics == want || res.lrc != "" || res.plain != "" {
			t.Errorf("%s: %+v, reached %v", lyric, res, reached)
		}
	}
}

// 存量里正文就是这一句的,判据升版本之后重扫标上纯音乐。
func TestDanceMusicPlaceholderMigratesStoredEntries(t *testing.T) {
	withTempMigrationState(t)
	withTempDecisionCache(t)
	markMigrationDone(migrationInstrumentalPlaceholder, 2)
	enrichMu.Lock()
	enrichCache.set("a|dj|", enrichEntry{Lyrics: bt(qqDanceMusicPlaceholder), LyricsSource: "qq"})
	enrichCache.set("a|spoken|", enrichEntry{Lyrics: bt("[00:00:00]此歌曲为没有填词的口白，请您欣赏"), LyricsSource: "qq"})
	enrichMu.Unlock()
	migrateInstrumentalPlaceholders()
	enrichMu.Lock()
	defer enrichMu.Unlock()
	if !enrichCache.at("a|dj|").Instrumental || enrichCache.at("a|spoken|").Instrumental {
		t.Errorf("dj = %v, spoken = %v", enrichCache.at("a|dj|").Instrumental, enrichCache.at("a|spoken|").Instrumental)
	}
}
