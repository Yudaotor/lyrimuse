package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// 波点的运行日志(bodianqueue.go):行的写法照真机日志,曲目是合成的。

const bodianLogPrefix = "2026-12-23 02:57:27.002 [I] "

func bodianLog(lines ...string) string {
	return bodianLogPrefix + strings.Join(lines, "\n"+bodianLogPrefix) + "\n"
}

func bodianRecommendLine(rest string) string {
	return "debugPrint/ [main.<fn>.<fn>:94] Add recommend list: " + rest
}

var bodianRecommendLog = []string{
	bodianRecommendLine("0: 101-同名歌-甲-"),
	bodianRecommendLine("1: 401-第二首-乙-7aN1/EEP+Qyt0Kk="),
	bodianRecommendLine("2: 402-第三首-A-Lin-f73s+jw/Kno9S="),
	"play: name: 推荐, index: 0, total: 3, name: 同名歌, id: 101, fsig: ",
	"play/getPlayInfo [Song.getPlayInfo:1011] 101:同名歌 quality=2 format=ogg bitrate=300",
	"play/getPlayInfo [Song.getPlayInfo:1011] 401:第二首 quality=2 format=ogg bitrate=300",
	"debugPrint/ [main.<fn>.<fn>:94] uri: https://example.com/?uid=1&token=secret&musicId=401",
	bodianRecommendLine("3: 403-第四首-丙&丁-"),
}

func withBodianLog(t *testing.T, name, text string) {
	t.Helper()
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, name), []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
	saved := bodianLogDirOverride
	reset := func() {
		bodianQueueMu.Lock()
		bodianQueuePath, bodianQueueSeen, bodianQueueOK = "", bodianQueue{}, false
		bodianQueueMu.Unlock()
	}
	bodianLogDirOverride = dir
	reset()
	t.Cleanup(func() { bodianLogDirOverride = saved; reset() })
}

func bodianTitles(tracks []upcomingTrack) string {
	var out []string
	for _, tr := range tracks {
		out = append(out, tr.title+"/"+tr.artist)
	}
	return strings.Join(out, " ")
}

// 日志末尾那一段里没切过模式时问 App;切过的按日志,不问。
func TestBodianUpcomingAsksAppForMode(t *testing.T) {
	withBodianData(t, bodianTestSongs[:1], nil)
	saved := playerPlaybackMode
	t.Cleanup(func() { playerPlaybackMode = saved })
	for _, c := range []struct {
		name, mode string
		answered   bool
		lines      []string
		want       string
		asked      int
	}{
		{"没切过,App 说单曲循环", playerModeRepeatOne, true, nil, "", 1},
		{"没切过,App 说列表循环", playerModeRepeatAll, true, nil, "第二首/乙", 1},
		{"没切过,App 读不出", playerModeRepeatOne, false, nil, "第二首/乙", 1},
		{"切过列表循环的不问", playerModeRepeatOne, true, []string{"更新播放模式=0"}, "第二首/乙", 0},
		{"切过单曲循环的不问", playerModeRepeatAll, true, []string{"更新播放模式=1"}, "", 0},
	} {
		asked := 0
		playerPlaybackMode = func(bundleID string) (string, bool) {
			if bundleID == bodianMusicBundleID {
				asked++
			}
			return c.mode, c.answered
		}
		withBodianLog(t, "log_0.log", bodianLog(append(bodianRecommendLog[:len(bodianRecommendLog):len(bodianRecommendLog)], c.lines...)...))
		got, ok := bodianUpcoming("甲", "同名歌", 1)
		if bodianTitles(got) != c.want || !ok || asked != c.asked {
			t.Errorf("%s: %q %v,问了 %d 次,应为 %q、%d 次", c.name, bodianTitles(got), ok, asked, c.want, c.asked)
		}
	}
}

func TestBodianUpcoming(t *testing.T) {
	savedMode := playerPlaybackMode
	playerPlaybackMode = func(string) (string, bool) { return "", false }
	t.Cleanup(func() { playerPlaybackMode = savedMode })
	songs := append(bodianTestSongs[:1:1], bodianTestSong{501, bodianTestJSON(501, "放过的下一首", "癸", "专辑", "1", "", 90)})
	lyric := func(ti, ar string) string {
		return "[ti:" + ti + "]\n[ar:" + ar + "]\n[00:01.000]<0,800>你\n"
	}
	withBodianData(t, songs, map[string]string{
		"402.lrc": lyric("第三首", "A-Lin"),
		"502.lrc": lyric("预存歌词的", "子"),
		"503.lrc": lyric("别的歌", "丑"),
	})
	single := func(next string) string {
		return bodianLog(append(bodianRecommendLog[:3:3], "play: name: 某歌单, index: 0, total: 30, name: 同名歌, id: 101, fsig: ",
			"play/getPlayInfo [Song.getPlayInfo:1011] 101:同名歌 quality=2 format=ogg bitrate=300",
			"play/getPlayInfo [Song.getPlayInfo:1011] "+next+" quality=2 format=ogg bitrate=300")...)
	}
	// 连着切歌:刚跳过的那首的取地址行到在自己的前面。
	skipped := func(late string, rest ...string) string {
		return bodianLog(append(append(bodianRecommendLog[:3:3], "play: name: 某歌单, index: 0, total: 30, name: 同名歌, id: 101, fsig: ", late), rest...)...)
	}
	fetch := func(song string) string {
		return "play/getPlayInfo [Song.getPlayInfo:1011] " + song + " quality=2 format=ogg bitrate=300"
	}
	then := func(log string, lines ...string) string { return log + bodianLog(lines...) }
	audition := func(id string) string {
		return `debugPrint/ [main.<fn>.<fn>:94] {"code":200,"data":{"audition":{"duration":80,"br":128,"start":0,"end":29,"id":` + id + `,"https":""},"status":3}}`
	}
	for _, c := range []struct {
		name, log string
		n         int
		want      string
		ok        bool
	}{
		{"推荐列表按顺序,后加的也算", bodianLog(bodianRecommendLog...), 5, "第二首/乙 第三首/A-Lin 第四首/丙&丁", true},
		{"只要两首", bodianLog(bodianRecommendLog...), 2, "第二首/乙 第三首/A-Lin", true},
		{"单曲循环不预取", bodianLog(append(bodianRecommendLog[:len(bodianRecommendLog):len(bodianRecommendLog)], "更新播放模式=1")...), 5, "", true},
		{"切回列表", bodianLog(append(bodianRecommendLog[:len(bodianRecommendLog):len(bodianRecommendLog)], "更新播放模式=1", "更新播放模式=0")...), 1, "第二首/乙", true},
		{"别的列表只有预取的那首,歌手查放过的歌", single("501:放过的下一首"), 5, "放过的下一首/癸", true},
		{"歌手查预存的歌词头", single("502:预存歌词的"), 5, "预存歌词的/子", true},
		{"切成随机后先前预取的作废", then(single("501:放过的下一首"), "更新播放模式=2"), 5, "", false},
		{"随机里重新预取的算", then(single("502:预存歌词的"), "更新播放模式=2", "play/getPlayInfo [Song.getPlayInfo:1011] 501:放过的下一首 quality=2 format=ogg bitrate=300"), 5, "放过的下一首/癸", true},
		{"切出随机同样作废", then(strings.Replace(single("501:放过的下一首"), "play: name", "更新播放模式=2\n"+bodianLogPrefix+"play: name", 1), "更新播放模式=0"), 5, "", false},
		{"单曲循环切一圈回来预取的还算", then(single("501:放过的下一首"), "更新播放模式=1", "更新播放模式=0"), 5, "放过的下一首/癸", true},
		{"下一首只能试听", then(single("101:同名歌"), audition("101"), audition("501")), 5, "放过的下一首/癸", true},
		{"在放的这首自己的试听不算下一首", then(single("501:放过的下一首"), audition("101")), 5, "放过的下一首/癸", true},
		{"刚跳过那首迟到的不算预取", skipped(fetch("501:放过的下一首")), 5, "", false},
		{"刚跳过那首迟到的试听不算预取", skipped(audition("501"), fetch("101:同名歌")), 5, "", false},
		{"迟到的之后照样认预取", skipped(fetch("502:预存歌词的"), fetch("101:同名歌"), fetch("501:放过的下一首")), 5, "放过的下一首/癸", true},
		{"换了一首重新等自己那行", then(single("502:预存歌词的"), "play: name: 某歌单, index: 1, total: 30, name: 别的歌, id: 777, fsig: ",
			"play: name: 某歌单, index: 0, total: 30, name: 同名歌, id: 101, fsig: ", fetch("777:别的歌"), fetch("501:放过的下一首")), 5, "", false},
		{"歌词头的歌名对不上", single("503:这一首"), 5, "", false},
		{"查不到歌手", single("504:没人认识"), 5, "", false},
		{"预取的就是在放的", single("101:同名歌"), 5, "", false},
		{"日志停在另一首", strings.Replace(single("501:放过的下一首"), "name: 同名歌, id: 101", "name: 另一首, id: 101", 1), 5, "", false},
		{"同名但不是放的那一版", strings.Replace(single("501:放过的下一首"), "name: 同名歌, id: 101", "name: 同名歌, id: 999", 1), 5, "", false},
		{"推荐列表那一格是另一首", bodianLog(append(bodianRecommendLog[:3:3], "play: name: 推荐, index: 1, total: 3, name: 同名歌, id: 101, fsig: ")...), 5, "", false},
		{"歌手里带连字符、没有别处可查", bodianLog(bodianRecommendLine("0: 101-同名歌-甲-"), bodianRecommendLine("1: 403-第四首-丙-丁-"),
			"play: name: 推荐, index: 0, total: 2, name: 同名歌, id: 101, fsig: "), 5, "", false},
		{"推荐列表开头不在这一段里", bodianLog(append(bodianRecommendLog[1:3:3], bodianRecommendLog[3], bodianRecommendLog[5])...), 5, "", false},
		{"列表开头不在这一段里,在放的那一格是另一首", bodianLog(append(bodianRecommendLog[1:3:3], bodianRecommendLog[7], "play: name: 推荐, index: 2, total: 4, name: 同名歌, id: 101, fsig: ")...), 5, "", false},
		{"列表从半截起,按序号对得上", bodianLog(bodianRecommendLine("6: 402-第三首-A-Lin-"), bodianRecommendLine("7: 101-同名歌-甲-"), bodianRecommendLine("8: 401-第二首-乙-"),
			"play: name: 推荐, index: 7, total: 12, name: 同名歌, id: 101, fsig: ", bodianRecommendLine("9: 403-第四首-丙&丁-")), 5, "第二首/乙 第四首/丙&丁", true},
		{"中间断过,从断开处重新起", bodianLog(bodianRecommendLine("0: 402-第三首-A-Lin-"), bodianRecommendLine("5: 101-同名歌-甲-"), bodianRecommendLine("6: 401-第二首-乙-"),
			"play: name: 推荐, index: 5, total: 7, name: 同名歌, id: 101, fsig: "), 5, "第二首/乙", true},
		{"换了一份新列表,从头重新起", bodianLog(bodianRecommendLine("3: 402-第三首-A-Lin-"), bodianRecommendLine("4: 403-第四首-丙-"), bodianRecommendLine("0: 101-同名歌-甲-"), bodianRecommendLine("1: 401-第二首-乙-"),
			"play: name: 推荐, index: 0, total: 2, name: 同名歌, id: 101, fsig: "), 5, "第二首/乙", true},
		{"空日志", "\n", 5, "", false},
	} {
		withBodianLog(t, "log_0.log", c.log)
		got, ok := bodianUpcoming("甲", "同名歌", c.n)
		if bodianTitles(got) != c.want || ok != c.ok {
			t.Errorf("%s: %q %v,应为 %q %v", c.name, bodianTitles(got), ok, c.want, c.ok)
		}
		if got, _ := upcomingFromQueue("甲", "同名歌", "", bodianMusicBundleID, 200, c.n); bodianTitles(got) != c.want {
			t.Errorf("%s: 预解析入口给的是 %q", c.name, bodianTitles(got))
		}
	}
}

// 换过日志文件时看最近写的那份;只读末尾。
func TestBodianLogTailAndNewest(t *testing.T) {
	withBodianData(t, bodianTestSongs[:1], nil)
	withBodianLog(t, "log_0.log", bodianLog("play: name: 推荐, index: 0, total: 1, name: 旧的, id: 9, fsig: "))
	old := time.Now().Add(-time.Hour)
	if err := os.Chtimes(filepath.Join(bodianLogDirOverride, "log_0.log"), old, old); err != nil {
		t.Fatal(err)
	}
	pad := strings.Repeat(bodianLogPrefix+"stat\n", bodianLogTailBytes/len(bodianLogPrefix+"stat\n")+10)
	text := bodianLog("play: name: 推荐, index: 7, total: 9, name: 太早, id: 8, fsig: ") + pad + bodianLog(bodianRecommendLog...)
	if err := os.WriteFile(filepath.Join(bodianLogDirOverride, "log_1.log"), []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
	q, ok := bodianReadQueue()
	if !ok || q.current.id != "101" || q.index != 0 || len(q.recommend) != 4 {
		t.Fatalf("queue = %+v %v", q, ok)
	}
}

// 刚换到新的一份日志:列表在上一份里、换歌行在新的这份里,接起来认;更早的不看。新的这份够长时不看上一份。
func TestBodianLogRotation(t *testing.T) {
	savedMode := playerPlaybackMode
	playerPlaybackMode = func(string) (string, bool) { return "", false }
	t.Cleanup(func() { playerPlaybackMode = savedMode })
	withBodianData(t, bodianTestSongs[:1], nil)
	list := []string{bodianRecommendLine("0: 101-同名歌-甲-"), bodianRecommendLine("1: 401-第二首-乙-7aN1/EEP+Qyt0Kk="), bodianRecommendLine("2: 403-第四首-丙&丁-")}
	play := func(id string) string {
		return "play: name: 推荐, index: 0, total: 3, name: 同名歌, id: " + id + ", fsig: "
	}
	pad := func(bytes int) string {
		return strings.Repeat(bodianLogPrefix+"stat\n", bytes/len(bodianLogPrefix+"stat\n"))
	}
	for _, c := range []struct {
		name  string
		files []string // 从旧到新
		want  string
	}{
		{"列表在上一份里", []string{bodianLog(play("9")), strings.TrimRight(bodianLog(append([]string{play("9")}, list...)...), "\n"), bodianLog(play("101"))}, "第二首/乙 第四首/丙&丁"},
		{"列表在再上一份里", []string{bodianLog(list...), bodianLog("stat"), bodianLog(play("101"))}, ""},
		{"新的这份够长", []string{bodianLog(list...), pad(bodianLogTailBytes+1000) + bodianLog(play("101"))}, ""},
		{"两份加起来只看这么长", []string{bodianLog(list...) + pad(bodianLogTailBytes*2/3), pad(bodianLogTailBytes/2) + bodianLog(play("101"))}, ""},
		{"上一份最后放的是别的", []string{bodianLog(append(list, play("9"))...), bodianLog(play("101"))}, "第二首/乙 第四首/丙&丁"},
	} {
		for _, names := range []string{"012", "210", "120"} { // 文件名的先后跟新旧无关
			withBodianLog(t, "log_x.txt", "")
			for i, text := range c.files {
				p := filepath.Join(bodianLogDirOverride, "log_"+names[i:i+1]+".log")
				at := time.Now().Add(time.Duration(i-len(c.files)) * time.Minute)
				if err := os.WriteFile(p, []byte(text), 0o600); err != nil {
					t.Fatal(err)
				}
				if err := os.Chtimes(p, at, at); err != nil {
					t.Fatal(err)
				}
			}
			if got, _ := bodianUpcoming("甲", "同名歌", 5); bodianTitles(got) != c.want {
				t.Errorf("%s(文件名 %s): %q,应为 %q", c.name, names, bodianTitles(got), c.want)
			}
		}
	}
}

// 放到一半预取了下一首、列表往后加、切了循环,戳都要变;别的日志行不算。
func TestBodianQueueStamp(t *testing.T) {
	stamp := func(lines ...string) string {
		withBodianLog(t, "log_0.log", bodianLog(lines...))
		return upcomingQueueStamp(bodianMusicBundleID)
	}
	base := bodianRecommendLog[:5:5]
	start := stamp(base...)
	if start == "" || stamp(append(base, "stat BOD_PLAY_MUSIC")...) != start {
		t.Errorf("无关的行不改戳: %q", start)
	}
	later := bodianRecommendLine("6: 402-第三首-A-Lin-")
	if stamp(bodianRecommendLog[0], bodianRecommendLog[3]) == stamp(later, bodianRecommendLog[3]) {
		t.Error("列表往后走了戳要变")
	}
	for _, line := range []string{bodianRecommendLog[5], bodianRecommendLog[7], "更新播放模式=1"} {
		if got := stamp(append(base, line)...); got == start || got == "" {
			t.Errorf("%q 之后戳要变: %q", line, got)
		}
	}
}

// 「我喜欢的」「最近播放」的曲目在本机库里:按库往后取;总数、在放的那一行、预取的那首有一样对不上就只给预取的。
func TestBodianStoredListUpcoming(t *testing.T) {
	savedMode := playerPlaybackMode
	mode := ""
	playerPlaybackMode = func(string) (string, bool) { return mode, mode != "" }
	t.Cleanup(func() { playerPlaybackMode = savedMode })
	song := func(id int, title string) bodianTestSong {
		return bodianTestSong{id, bodianTestJSON(id, title, "甲", "专辑", "1", "", 100+id)}
	}
	a, b, c, d := song(1, "一"), song(2, "二"), song(3, "三"), song(4, "四")
	log := func(list string, index, total int, title string, id int, next string, more ...string) string {
		return bodianLog(append([]string{
			fmt.Sprintf("play: name: %s, index: %d, total: %d, name: %s, id: %d, fsig: ", list, index, total, title, id),
			fmt.Sprintf("play/getPlayInfo [Song.getPlayInfo:1011] %d:%s quality=2 format=ogg bitrate=300", id, title),
			"play/getPlayInfo [Song.getPlayInfo:1011] " + next + " quality=2 format=ogg bitrate=300",
		}, more...)...)
	}
	const liked = "某人喜欢的音乐"
	for _, tc := range []struct {
		name           string
		history, liked []bodianTestSong // 按写进库的先后
		log, title     string
		mode           string
		want           string
	}{
		{"我喜欢的,从第二首往后", []bodianTestSong{b}, []bodianTestSong{a, b, c, d}, log(liked, 1, 4, "二", 2, "3:三"), "二", "", "三/甲 四/甲"},
		{"没有历史也认得出歌手", nil, []bodianTestSong{a, b, c}, log(liked, 0, 3, "一", 1, "2:二"), "一", "", "二/甲 三/甲"},
		{"总数不等", []bodianTestSong{c, b}, []bodianTestSong{a, b, c, d}, log(liked, 1, 5, "二", 2, "3:三"), "二", "", "三/甲"},
		{"第 index 行不是在放的", []bodianTestSong{c, b}, []bodianTestSong{a, d, c, b}, log(liked, 1, 4, "二", 2, "3:三"), "二", "", "三/甲"},
		{"下一行不是预取的", []bodianTestSong{d, b}, []bodianTestSong{a, b, c, d}, log(liked, 1, 4, "二", 2, "4:四"), "二", "", "四/甲"},
		{"随机", []bodianTestSong{c, b}, []bodianTestSong{a, b, c, d}, log(liked, 1, 4, "二", 2, "3:三", "更新播放模式=2", "play/getPlayInfo [Song.getPlayInfo:1011] 3:三 quality=2 format=ogg bitrate=300"), "二", "", "三/甲"},
		{"随机,日志里没切过、App 说的", []bodianTestSong{c, b}, []bodianTestSong{a, b, c, d}, log(liked, 1, 4, "二", 2, "3:三"), "二", playerModeShuffle, "三/甲"},
		{"最后一首绕回第一首", []bodianTestSong{a, d}, []bodianTestSong{a, b, c, d}, log(liked, 3, 4, "四", 4, "1:一"), "四", "", "一/甲"},
		{"最近播放,刚从第一首放起", []bodianTestSong{d, c, b, a}, nil, log("最近播放", 0, 4, "一", 1, "2:二"), "一", "", "二/甲 三/甲 四/甲"},
		{"最近播放,第二首已经挪到最前", []bodianTestSong{d, c, a, b}, nil, log("最近播放", 1, 4, "二", 2, "3:三"), "二", "", "三/甲 四/甲"},
		{"最近播放,第二首还没写进库", []bodianTestSong{d, c, b, a}, nil, log("最近播放", 1, 4, "二", 2, "3:三"), "二", "", "三/甲 四/甲"},
		{"最近播放,往回切过、先后变了", []bodianTestSong{d, c, b, a}, nil, log("最近播放", 1, 4, "二", 2, "4:四"), "二", "", "四/甲"},
		{"推荐不查本机库", []bodianTestSong{c, b}, []bodianTestSong{a, b, c, d}, log("推荐", 1, 4, "二", 2, "3:三"), "二", "", "三/甲"},
		{"别的列表不查历史库", []bodianTestSong{d, c, b, a}, nil, log("某歌单", 0, 4, "一", 1, "2:二"), "一", "", "二/甲"},
	} {
		withBodianData(t, tc.history, nil)
		if tc.liked != nil {
			bodianWriteList(t, filepath.Join(filepath.Dir(bodianDBOverride), "100_self_collect_songlist.db"), "songs_data", tc.liked)
		}
		withBodianLog(t, "log_0.log", tc.log)
		mode = tc.mode
		if got, _ := bodianUpcoming("甲", tc.title, 5); bodianTitles(got) != tc.want {
			t.Errorf("%s: %q,应为 %q", tc.name, bodianTitles(got), tc.want)
		}
	}
	withBodianData(t, []bodianTestSong{d, c, b, a}, nil)
	withBodianLog(t, "log_0.log", log("最近播放", 0, 4, "一", 1, "2:二"))
	if got, _ := bodianUpcoming("甲", "一", 2); bodianTitles(got) != "二/甲 三/甲" || got[0].duration != 102 {
		t.Errorf("只要两首、带时长: %v", got)
	}
}
