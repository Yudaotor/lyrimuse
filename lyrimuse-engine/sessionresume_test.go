package main

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// 引擎重启时正在放的那一首接着计时(sessionresume.go)。判错的代价两头都是收听记错:不续接 = 前后两段各自不够门槛、
// 合起来够的那次两边都不记;续接错 = 已经记过的再记一次,或者把另一次播放算进这一次。

// resumePoller:App 进程 42 正在放 track、play_seq 7(同一次起播)。
func resumePoller(t *testing.T, track snapshot, tracks ...snapshot) *poller {
	t.Helper()
	p := handleTestPoller(t, append([]snapshot{track}, tracks...)...)
	p.app = &appPlayback{marks: appPlaybackMarks{pid: 42, playSeq: 7, key: track.key()}}
	return p
}

// resumeRecord:上一个进程在 at(-2) 退出时记下的这一首,最后一拍在 at(-5)、位置 lastPos。
func resumeRecord(track snapshot, at func(int) time.Time, startedAgo int, played, lastPos float64, sent bool) *sessionResumeFile {
	return &sessionResumeFile{Key: track.key(), AppPID: 42, PlaySeq: 7, StartedAt: at(-startedAgo).Unix(), PlayedSecs: played,
		ListenSent: sent, LastfmSettled: sent, LastSeenAt: at(-5).UnixMilli(), LastSeenPos: lastPos, LastSeenHasPos: true,
		SavedAt: at(-2).UnixMilli()}
}

// longSong:10 分钟的歌,门槛 240 s(listenCapSecs)。
func longSong(pos float64, at time.Time) snapshot {
	s := handleSong("Long Song", pos, at)
	s.Duration = 600
	return s
}

// 重启前已经过了门槛、提交过:续接回来接着计时,开播时刻是原来的,重启后再放够一个门槛也不再提交。
func TestSessionResumeAfterListenSentDoesNotResubmit(t *testing.T) {
	at := handleClock()
	song := longSong(0, time.Time{})
	p := resumePoller(t, song)
	p.resume = resumeRecord(song, at, 260, 250, 250, true)
	for s := 0; s <= 250; s += 10 {
		handleTick(p, at(s), longSong(float64(255+s), at(s)))
	}
	if !p.sess.startedAt.Equal(time.Unix(at(-260).Unix(), 0)) || !p.sess.listenSent || !p.sess.lastfmSettled {
		t.Fatalf("该续接原来那次收听: started=%v sent=%v settled=%v", p.sess.startedAt, p.sess.listenSent, p.sess.lastfmSettled)
	}
	if p.sess.submitting || len(p.submitsInflight) != 0 {
		t.Fatalf("重启前已经提交过,续接回来不该再提交: played=%v", p.sess.playedSecs)
	}
	if p.resume != nil {
		t.Error("续接记录只用一次")
	}
}

// 重启前没过门槛:已播时长接着算,空档按 App 报的位置补,合起来过了门槛提交一次,开播时刻是原来的。
func TestSessionResumeAccruesAcrossRestart(t *testing.T) {
	at := handleClock()
	song := handleSong("浮夸", 0, time.Time{})
	p := resumePoller(t, song)
	p.resume = resumeRecord(song, at, 70, 60, 60, false)
	handleTick(p, at(0), handleSong("浮夸", 65, at(0)))
	if p.sess.playedSecs != 65 {
		t.Fatalf("空档按位置补(60 → 65): played=%v", p.sess.playedSecs)
	}
	handleTick(p, at(40), handleSong("浮夸", 105, at(40)))
	r, ok := p.submitsInflight[p.sess]
	if !ok || r.startedAt != at(-70).Unix() {
		t.Fatalf("合起来过了门槛该按原来的开播时刻提交一次: inflight=%v started=%d played=%v", ok, r.startedAt, p.sess.playedSecs)
	}
}

// 重启前 Last.fm 那一路还挂着等 scrobble 时点(LB 已经提交):续接回来照原来的开播时刻接着挂。
func TestSessionResumeKeepsPendingLastfmListen(t *testing.T) {
	at := handleClock()
	song := handleSong("浮夸", 0, time.Time{})
	p := resumePoller(t, song)
	r := resumeRecord(song, at, 150, 120, 120, true)
	r.LastfmSettled, r.LastfmPending = false, true
	p.resume = r
	saved := features().LastfmScrobblePoint
	featuresRef().LastfmScrobblePoint = scrobblePoint90
	t.Cleanup(func() { featuresRef().LastfmScrobblePoint = saved })
	handleTick(p, at(0), handleSong("浮夸", 125, at(0)))
	if p.sess.lastfmPending == nil || p.sess.lastfmPending.startedAt != at(-150).Unix() || p.sess.lastfmSettled {
		t.Fatalf("挂着的 Last.fm 收听该接着挂: %+v settled=%v", p.sess.lastfmPending, p.sess.lastfmSettled)
	}
}

// 不续接的几种:重启后换了歌、离退出太久、App 重新放了一遍(play_seq 变了)、App 换了进程。都按新开播从零计时。
func TestSessionResumeRejects(t *testing.T) {
	at := handleClock()
	song := handleSong("浮夸", 0, time.Time{})
	other := handleSong("十年", 0, time.Time{})
	cases := []struct {
		name  string
		first snapshot
		edit  func(p *poller, r *sessionResumeFile)
	}{
		{"换了歌", other, func(p *poller, r *sessionResumeFile) { p.app.marks.key = other.key() }},
		{"间隔太长", song, func(p *poller, r *sessionResumeFile) {
			r.SavedAt = at(0).Add(-nullResumeGraceWindow - time.Second).UnixMilli()
		}},
		{"重新起播", song, func(p *poller, r *sessionResumeFile) { p.app.marks.playSeq = 8 }},
		{"App 换了进程", song, func(p *poller, r *sessionResumeFile) { p.app.marks.pid = 43 }},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			p := resumePoller(t, song, other)
			r := resumeRecord(song, at, 70, 60, 60, true)
			c.edit(p, r)
			p.resume = r
			first := c.first
			first.Position, first.AnchorTS = 65, at(0)
			handleTick(p, at(0), first)
			if p.sess.listenSent || p.sess.playedSecs != 0 || !p.sess.startedAt.Equal(at(0)) {
				t.Fatalf("不该续接: sent=%v played=%v started=%v", p.sess.listenSent, p.sess.playedSecs, p.sess.startedAt)
			}
			if p.resume != nil {
				t.Error("没用上也只给第一次开的会话,之后作废")
			}
		})
	}
}

// 退出时记、启动时读回并删掉;当前会话不是 App 报的那一首时不记。
func TestSessionResumeSaveAndTake(t *testing.T) {
	saved := sessionResumePath
	sessionResumePath = filepath.Join(t.TempDir(), "session-resume.json")
	t.Cleanup(func() { sessionResumePath = saved })
	at := handleClock()
	song := handleSong("浮夸", 0, time.Time{})
	p := resumePoller(t, song)
	handleTick(p, at(0), handleSong("浮夸", 0, at(0)))
	handleTick(p, at(10), handleSong("浮夸", 10, at(10)))
	p.sess.listenSent = true
	p.saveSessionResume(at(11))
	r := takeSessionResume(sessionResumePath)
	if r == nil || r.Key != song.key() || r.AppPID != 42 || r.PlaySeq != 7 || r.PlayedSecs != 10 || !r.ListenSent ||
		r.StartedAt != at(0).Unix() || r.LastSeenAt != at(10).UnixMilli() || r.LastSeenPos != 10 || r.SavedAt != at(11).UnixMilli() {
		t.Fatalf("读回的记录不对: %+v", r)
	}
	if _, err := os.Stat(sessionResumePath); !os.IsNotExist(err) {
		t.Error("读回之后该删掉文件")
	}
	p.app.marks.key = "别的歌"
	p.saveSessionResume(at(12))
	if _, err := os.Stat(sessionResumePath); !os.IsNotExist(err) {
		t.Error("当前会话不是 App 报的那一首时不该记")
	}
}

// 退出兜底:过了门槛还没提交的那一首当场提交,记下的续接状态是「已提交」—— 重启后续接回来不会再提交一次。
func TestFlushSessionOnExitRecordsListenSent(t *testing.T) {
	saved := sessionResumePath
	sessionResumePath = filepath.Join(t.TempDir(), "session-resume.json")
	t.Cleanup(func() { sessionResumePath = saved })
	at := handleClock()
	song := handleSong("浮夸", 0, time.Time{})
	p := resumePoller(t, song)
	handleTick(p, at(0), handleSong("浮夸", 0, at(0)))
	p.sess.submitting = true // 活路径那次提交还在飞:drainSubmitsOnExit 不管当前会话,由兜底同步再交一次
	p.sess.playedSecs = 150
	p.exitFlushCtx = context.Background()
	p.flushSessionOnExit(p.exitFlushCtx)
	r := takeSessionResume(sessionResumePath)
	if r == nil || !r.ListenSent || !r.LastfmSettled {
		t.Fatalf("退出兜底交过了,记下的该是已提交: %+v", r)
	}
}

// 重启前这一首已认成测试播放、还没到门槛,开关在重启前后被收掉:续接回来照旧不宣布、不提交,退出时也照样记下。
func TestSessionResumeKeepsScrobbleHold(t *testing.T) {
	withScrobbleHold(t)
	at := handleClock()
	song := handleSong("浮夸", 0, time.Time{})
	p := resumePoller(t, song)
	r := resumeRecord(song, at, 70, 60, 60, false)
	r.ScrobbleHold = "test mode until 2026-11-19T00:00:00Z"
	p.resume = r
	for s := 0; s <= 60; s += 10 {
		handleTick(p, at(s), handleSong("浮夸", float64(65+s), at(s)))
	}
	if p.sess.scrobbleHold != r.ScrobbleHold || p.sess.announcing || len(p.submitsInflight) != 0 || !p.sess.listenSent {
		t.Fatalf("续接回来照旧挡: hold=%q announcing=%v inflight=%d sent=%v",
			p.sess.scrobbleHold, p.sess.announcing, len(p.submitsInflight), p.sess.listenSent)
	}
	if !p.parked.holds(song.Bundle, song.Artist, song.Title) {
		t.Fatal("续接回来的开关期测试播放记成这个播放器停着的测试曲")
	}
	path := filepath.Join(t.TempDir(), "resume.json")
	saved := sessionResumePath
	sessionResumePath = path
	t.Cleanup(func() { sessionResumePath = saved })
	p.saveSessionResume(at(61))
	if got := takeSessionResume(path); got == nil || got.ScrobbleHold != r.ScrobbleHold {
		t.Fatalf("退出时记下测试播放的原因: %+v", got)
	}

	// 没认成测试播放的照常:续接回来过门槛提交一次。
	q := resumePoller(t, song)
	q.resume = resumeRecord(song, at, 70, 60, 60, false)
	for s := 0; s <= 60; s += 10 {
		handleTick(q, at(s), handleSong("浮夸", float64(65+s), at(s)))
	}
	if q.sess.scrobbleHold != "" || len(q.submitsInflight) != 1 {
		t.Fatalf("真歌续接照常提交: hold=%q inflight=%d", q.sess.scrobbleHold, len(q.submitsInflight))
	}
}

// 重启前后换了播放器(App 的 play_seq 没加,照样认得出是同一次起播):挡不挡跟退出时一样的照常续接,不一样的不续,
// 免得挡着的时长算进真收听、或者真收听接着被挡。退出时记下的是当时那个播放器。
func TestSessionResumeSplitsOnHeldPlayerSwitch(t *testing.T) {
	const tested, real = "com.coolapk.Muso", "com.apple.Music"
	at := handleClock()
	song := func(bundle string, pos float64, s int) snapshot {
		out := handleSong("浮夸", pos, at(s))
		out.Bundle = bundle
		return out
	}
	for _, c := range []struct {
		name, from, to, hold string
		resumed, held        bool
	}{
		{"挡着的换到真的", tested, real, "test mode until 2026-11-19T00:00:00Z", false, false},
		{"真的换到挡着的", real, tested, "", false, true},
		{"没换,挡着", tested, tested, "test mode until 2026-11-19T00:00:00Z", true, true},
		{"都不挡的两家", real, "com.spotify.client", "", true, false},
		{"旧版本没记播放器", "", real, "", true, false},
	} {
		t.Run(c.name, func(t *testing.T) {
			withScrobbleHold(t, scopedLease("s", tested, at(0), at(0).Add(time.Hour)))
			withParkedTestTracks(t)
			p := resumePoller(t, song(c.to, 0, 0))
			r := resumeRecord(song(c.to, 0, 0), at, 70, 60, 60, false)
			r.ScrobbleHold, r.Player = c.hold, c.from
			p.resume = r
			handleTick(p, at(0), song(c.to, 65, 0))
			if resumed := p.sess.playedSecs != 0; resumed != c.resumed || (p.sess.scrobbleHold != "") != c.held {
				t.Fatalf("resumed=%v(played=%v) hold=%q", resumed, p.sess.playedSecs, p.sess.scrobbleHold)
			}
		})
	}

	saved := sessionResumePath
	sessionResumePath = filepath.Join(t.TempDir(), "session-resume.json")
	t.Cleanup(func() { sessionResumePath = saved })
	withScrobbleHold(t)
	p := resumePoller(t, song(real, 0, 0))
	handleTick(p, at(0), song(real, 0, 0))
	handleTick(p, at(10), song("com.spotify.client", 10, 10))
	p.saveSessionResume(at(11))
	if r := takeSessionResume(sessionResumePath); r == nil || r.Player != "com.spotify.client" {
		t.Fatalf("记下退出时那个播放器: %+v", r)
	}
}

// 退出时 LB 那一条还挂着、续接没接上(换了歌):记一行 "bn",补交不交它;接上了的不记。
func TestSessionResumeDroppedMarksLBNotDue(t *testing.T) {
	at := handleClock()
	song, other := handleSong("浮夸", 0, time.Time{}), handleSong("十年", 0, time.Time{})
	bnLines := func() []listenLogLine {
		var out []listenLogLine
		data, _ := os.ReadFile(listenLogPath)
		for _, ln := range strings.Split(string(data), "\n") {
			var l listenLogLine
			if json.Unmarshal([]byte(ln), &l) == nil && l.T == "bn" {
				out = append(out, l)
			}
		}
		return out
	}
	p := resumePoller(t, song, other)
	r := resumeRecord(song, at, 130, 60, 60, false)
	r.LBPending = true
	p.app.marks.key = other.key()
	p.resume = r
	first := other
	first.Position, first.AnchorTS = 5, at(0)
	handleTick(p, at(0), first)
	if got := bnLines(); len(got) != 1 || got[0].UTS != r.StartedAt {
		t.Fatalf("续接丢掉、LB 那一条还挂着:该记一行 bn,got %+v", got)
	}

	q := resumePoller(t, song)
	r2 := resumeRecord(song, at, 130, 60, 60, false)
	r2.LBPending = true
	q.resume = r2
	before := len(bnLines())
	handleTick(q, at(0), handleSong("浮夸", 65, at(0)))
	if q.sess.lbPending == nil || len(bnLines()) != before {
		t.Fatalf("接上了的照常挂着、不记 bn: pending=%v bn=%d→%d", q.sess.lbPending != nil, before, len(bnLines()))
	}

	w := resumePoller(t, song, other)
	w.app.marks.key = other.key()
	w.resume = resumeRecord(song, at, 130, 60, 60, false)
	before = len(bnLines())
	handleTick(w, at(0), first)
	if len(bnLines()) != before {
		t.Fatalf("续接丢掉、但 LB 那一条没挂着:不记 bn,bn=%d→%d", before, len(bnLines()))
	}
}
