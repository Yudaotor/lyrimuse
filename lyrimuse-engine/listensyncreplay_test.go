package main

import (
	"bufio"
	"encoding/json"
	"os"
	"sort"
	"testing"
	"time"
)

// 拿本机两份全量副本回放判重(LYRIMUSE_SYNC_REPLAY_LB = App 的 ListenBrainz 收听历史文件,LYRIMUSE_SYNC_REPLAY_LFM = 每行
// {"t","a","n"} 的 Last.fm 导出),只在重叠的那段里两个方向各跑一次 planListenSync,打出各档配对数。没给这两个环境变量就跳过。
func TestListenSyncReplayAgainstLocalCopies(t *testing.T) {
	lbPath, lfmPath := os.Getenv("LYRIMUSE_SYNC_REPLAY_LB"), os.Getenv("LYRIMUSE_SYNC_REPLAY_LFM")
	if lbPath == "" || lfmPath == "" {
		t.Skip("set LYRIMUSE_SYNC_REPLAY_LB and LYRIMUSE_SYNC_REPLAY_LFM to replay")
	}
	raw, err := os.ReadFile(lbPath)
	if err != nil {
		t.Fatal(err)
	}
	type replayPart struct {
		Forms map[string][]struct {
			Artist string `json:"artist"`
			Title  string `json:"title"`
			Plays  []struct {
				T int64 `json:"t"`
			} `json:"plays"`
		} `json:"forms"`
	}
	var hist struct {
		Settled replayPart `json:"settled"`
		Tail    replayPart `json:"tail"`
	}
	if err := json.Unmarshal(raw, &hist); err != nil {
		t.Fatal(err)
	}
	var lb []syncListen
	for _, part := range []replayPart{hist.Settled, hist.Tail} {
		for _, forms := range part.Forms {
			for _, f := range forms {
				for _, p := range f.Plays {
					lb = append(lb, syncListen{UTS: p.T, Artist: f.Artist, Title: f.Title, Client: "Pano Scrobbler"})
				}
			}
		}
	}
	fh, err := os.Open(lfmPath)
	if err != nil {
		t.Fatal(err)
	}
	defer fh.Close()
	var lfm []syncListen
	sc := bufio.NewScanner(fh)
	sc.Buffer(make([]byte, 1<<20), 1<<20)
	for sc.Scan() {
		var d struct {
			T int64  `json:"t"`
			A string `json:"a"`
			N string `json:"n"`
		}
		if json.Unmarshal(sc.Bytes(), &d) == nil && d.T > 0 {
			lfm = append(lfm, syncListen{UTS: d.T, Artist: d.A, Title: d.N})
		}
	}
	sort.Slice(lb, func(i, j int) bool { return lb[i].UTS < lb[j].UTS })
	sort.Slice(lfm, func(i, j int) bool { return lfm[i].UTS < lfm[j].UTS })
	lo, hi := max(lb[0].UTS, lfm[0].UTS), min(lb[len(lb)-1].UTS, lfm[len(lfm)-1].UTS)
	clip := func(in []syncListen) []syncListen {
		var out []syncListen
		for _, l := range in {
			if l.UTS >= lo && l.UTS <= hi {
				out = append(out, l)
			}
		}
		return out
	}
	lbW, lfmW := clip(lb), clip(lfm)
	now := time.Unix(hi, 0).Add(2 * time.Hour)
	for _, c := range []struct {
		dir      string
		from, to []syncListen
	}{{listenSyncLBToLFM, lbW, lfmW}, {listenSyncLFMToLB, lfmW, lbW}} {
		p := planListenSync(listenSyncPlanInput{Dir: c.dir, From: c.from, To: c.to, ToReadable: true, Now: now, Since: lo})
		cands := p.Matched + len(p.Send)
		t.Logf("%s: window %s..%s from=%d (distinct candidates %d) to=%d matched=%d (%.2f%%) exact=%d near=%d end=%d only-on-this-side=%d",
			c.dir, time.Unix(lo, 0).Format(time.DateOnly), time.Unix(hi, 0).Format(time.DateOnly), len(c.from), cands, len(c.to),
			p.Matched, 100*float64(p.Matched)/float64(max(cands, 1)), p.MatchedExact, p.MatchedNear, p.MatchedEnd, len(p.Send))
		t.Logf("%s: near matches by artist family only (title family differs): %d (%.3f%% of matched)", c.dir, p.MatchedNearArtistOnly,
			100*float64(p.MatchedNearArtistOnly)/float64(max(p.Matched, 1)))
	}
}
