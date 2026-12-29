package main

import (
	"context"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestMBRecordingsDue(t *testing.T) {
	now := time.Unix(2_000_000_000, 0)
	entries := enrichMapOf(map[string]enrichEntry{
		"A|Song|One":         {ISRCs: []string{"USAAA1100003", "USAAA1100001"}},
		"A|Song|Two":         {ISRCs: []string{"USAAA1100001"}},
		"A|Song (Live)|Tour": {ISRCs: []string{"USAAA1100009"}},
		"A|Other|X":          {ISRCs: []string{"USAAA1100002"}},
	})
	have := map[string]mbISRCRecord{"USAAA1100002": {Checked: now.Add(-time.Hour).Unix()}}
	got := mbRecordingsDue(entries, have, now)
	if !slices.Equal(got, []string{"USAAA1100001", "USAAA1100003"}) {
		t.Errorf("只问级别够格的号(带版本词那条检索配的号不问)、刚问过的不问、同一个号只问一次: %v", got)
	}
}

func TestFetchMBRecordings(t *testing.T) {
	var codes []string
	for i := range 450 {
		codes = append(codes, "C"+time.Duration(i).String())
	}
	asked, last := 0, map[string]int{}
	busy := &mbStatusError{status: http.StatusServiceUnavailable, retryAfter: time.Second}
	lookup := func(_ context.Context, code string) (mbISRCRecord, error) {
		asked++
		last[code] = asked
		if asked >= 100 && asked < 120 {
			return mbISRCRecord{}, busy
		}
		return mbISRCRecord{Recording: "r-" + code, Recordings: 1}, nil
	}
	saves := 0
	have := map[string]mbISRCRecord{}
	now := time.Unix(2_000_000_000, 0)
	settled := fetchMBRecordings(context.Background(), codes, have, now, 0, lookup, map[string]bool{}, func() { saves++ })
	if settled != 450 || asked != 470 || len(have) != 450 {
		t.Errorf("连着 20 次被限流也不停、每个都问成:settled=%d asked=%d have=%d", settled, asked, len(have))
	}
	if last[codes[99]] != 451 || last[codes[119]] != 120 {
		t.Errorf("被限流的号放回队尾、先问后面的:第 100 个号最后在第 %d 次问,第 120 个在第 %d 次", last[codes[99]], last[codes[119]])
	}
	if want := 450 / mbRecordingsSaveEvery; saves != want {
		t.Errorf("每问成 %d 个落一次盘,应为 %d 次,得到 %d", mbRecordingsSaveEvery, want, saves)
	}
	if rec := have[codes[0]]; rec.Recording != "r-"+codes[0] || rec.Checked != now.Unix() {
		t.Errorf("记下录音 id 和问的时刻: %+v", rec)
	}
}

// 一个号总超时不卡住整轮:试 2 次挪到队尾、先问后面的,队尾再试 2 次就这一轮不问了,下一轮排在最后。被限流挡下的不算这个号的。
func TestFetchMBRecordingsMovesSlowCodeLast(t *testing.T) {
	var asked []string
	timeout := fmt.Errorf("get: %w", context.DeadlineExceeded)
	fail := map[string]error{"B": timeout}
	lookup := func(_ context.Context, code string) (mbISRCRecord, error) {
		asked = append(asked, code)
		return mbISRCRecord{Recordings: 1, Recording: "r-" + code}, fail[code]
	}
	slow := map[string]bool{}
	run := func() (int, string) {
		asked = nil
		n := fetchMBRecordings(context.Background(), []string{"A", "B", "C", "D"}, map[string]mbISRCRecord{}, time.Unix(1, 0), 0, lookup, slow, func() {})
		return n, strings.Join(asked, "")
	}
	if n, got := run(); n != 3 || got != "ABBCDBB" {
		t.Errorf("第一轮问成 %d 个、顺序 %s, want 3 个 ABBCDBB", n, got)
	}
	if n, got := run(); n != 3 || got != "ACDBB" {
		t.Errorf("下一轮排在最后: %d 个 %s, want 3 个 ACDBB", n, got)
	}
	delete(fail, "B")
	if n, _ := run(); n != 4 || slow["B"] {
		t.Errorf("问成了就不再记着: %d %v", n, slow)
	}
	// 断网时每个号都不成,照旧连续 mbRecordingsMaxFailures 次就停。
	for _, c := range []string{"A", "B", "C", "D"} {
		fail[c] = timeout
	}
	if n, got := run(); n != 0 || len(got) != mbRecordingsMaxFailures {
		t.Errorf("断网: %d 个、问了 %s", n, got)
	}
	// 被限流、被本机停手窗口挡下:让给后面的,不记成问着总不成的号。
	clear(slow)
	for _, err := range []error{&mbStatusError{status: http.StatusServiceUnavailable}, errHostGuarded} {
		fail = map[string]error{"A": err}
		held := lookup
		lookup = func(ctx context.Context, code string) (mbISRCRecord, error) {
			if len(asked) == 6 {
				clear(fail)
			}
			return held(ctx, code)
		}
		if n, got := run(); n != 4 || got != "ABCDAAA" || len(slow) != 0 {
			t.Errorf("%v: %d 个 %s slow=%v, want 4 个 ABCDAAA", err, n, got, slow)
		}
		lookup = held
	}
	// 断断续续的超时中间夹着限流应答:连得上,重新数,不当成断网。
	seq := []error{timeout, timeout, timeout, timeout, mbBusyErr(), timeout, timeout, timeout, timeout, nil}
	i := 0
	if n := fetchMBRecordings(context.Background(), []string{"A", "B", "C", "D", "E", "F"}, map[string]mbISRCRecord{}, time.Unix(1, 0), 0,
		func(context.Context, string) (mbISRCRecord, error) {
			i++
			return mbISRCRecord{}, seq[min(i, len(seq))-1]
		}, map[string]bool{}, func() {}); n == 0 {
		t.Error("中间收到过限流应答,不该当成断网停下")
	}
}

// 号不同、MusicBrainz 上是同一个录音的两条写法并成一首;一个号对上几条录音的不用;时长差过闸的不连;检索配的号不用。
func TestSongEntityMBRecordingEdges(t *testing.T) {
	recs := map[string]mbISRCRecord{
		"HKC382400008": {Recording: "c263de6a", Recordings: 1},
		"QNSM12400583": {Recording: "c263de6a", Recordings: 1},
		"USUM71814888": {Recordings: 2},
		"USUM71814889": {Recordings: 2},
		"USAAA1100009": {Recording: "live", Recordings: 1},
		"USAAA1100008": {Recording: "live", Recordings: 1},
	}
	build := func(vs []songVariant) map[string]string {
		attachMBRecordings(vs, recs)
		_, of := songTestBuild(t, vs, nil)
		return of
	}
	of := build([]songVariant{
		songTestVariant("方大同|那沙漠里的水|梦想家", enrichEntry{DurationSecs: 161, ISRCs: []string{"QNSM12400583"}}, nil),
		songTestVariant("Khalil Fong|Oasis|The Dreamer", enrichEntry{DurationSecs: 161.3, ISRCs: []string{"HKC382400008"}}, nil),
		songTestVariant("Post Malone|Sunflower|A", enrichEntry{DurationSecs: 158, ISRCs: []string{"USUM71814888"}}, nil),
		songTestVariant("Post Malone|Girasol|B", enrichEntry{DurationSecs: 158.1, ISRCs: []string{"USUM71814889"}}, nil),
	})
	if !songTestSame(of, "方大同|那沙漠里的水|梦想家", "Khalil Fong|Oasis|The Dreamer") {
		t.Error("号不同、同一个录音的两条写法应当并成一首")
	}
	if songTestSame(of, "Post Malone|Sunflower|A", "Post Malone|Girasol|B") {
		t.Error("一个号对上几条录音的不当证据")
	}
	of = build([]songVariant{
		songTestVariant("方大同|那沙漠里的水|梦想家", enrichEntry{DurationSecs: 161, ISRCs: []string{"QNSM12400583"}}, nil),
		songTestVariant("Khalil Fong|Oasis|The Dreamer", enrichEntry{DurationSecs: 170, ISRCs: []string{"HKC382400008"}}, nil),
		songTestVariant("A|Song|Tour", enrichEntry{DurationSecs: 200, ISRCs: []string{"USAAA1100009"},
			ISRCLevels: map[string]string{"USAAA1100009": isrcLevelSearched}}, nil),
		songTestVariant("A|Other Name|Y", enrichEntry{DurationSecs: 200, ISRCs: []string{"USAAA1100008"}}, nil),
	})
	if songTestSame(of, "方大同|那沙漠里的水|梦想家", "Khalil Fong|Oasis|The Dreamer") {
		t.Error("时长差过闸的不连")
	}
	if songTestSame(of, "A|Song|Tour", "A|Other Name|Y") {
		t.Error("记成检索配的号不当证据,它查到的录音也不用")
	}
}

func TestConfidentISRC(t *testing.T) {
	cases := []struct {
		e    enrichEntry
		want string
	}{
		{enrichEntry{ISRCs: []string{"USAAA1100002", "USAAA1100001"}, ISRCLevels: map[string]string{
			"USAAA1100001": isrcLevelVerified, "USAAA1100002": isrcLevelPlayer}}, "USAAA1100002"},
		{enrichEntry{ISRCs: []string{"USAAA1100003", "USAAA1100001"}, ISRCLevels: map[string]string{
			"USAAA1100001": isrcLevelVerified, "USAAA1100003": isrcLevelVerified}}, "USAAA1100001"},
		{enrichEntry{ISRCs: []string{"USAAA1100001"}, ISRCLevels: map[string]string{"USAAA1100001": isrcLevelSearched}}, ""},
		{enrichEntry{ISRCs: []string{"USAAA1100001"}}, ""},
	}
	for i, c := range cases {
		if got := c.e.confidentISRC(); got != c.want {
			t.Errorf("#%d: %q,应为 %q", i, got, c.want)
		}
	}
}

// ListenBrainz 上报:记了级别的号报 isrc,MusicBrainz 唯一命中的再报 recording_mbid;一号多录音的只报 isrc。
func TestLBMetaRecordingIdentity(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("LYRIMUSE_CONFIG_DIR", dir)
	if err := writeMBRecordings(mbRecordingsPath(), map[string]mbISRCRecord{
		"HKC382400008": {Recording: "c263de6a", Recordings: 1},
		"USUM71814888": {Recordings: 2},
	}); err != nil {
		t.Fatal(err)
	}
	withEnrichCache(t, enrichMapOf(map[string]enrichEntry{
		enrichKey("方大同", "那沙漠里的水", "梦想家"):          {ISRCs: []string{"HKC382400008"}, ISRCLevels: map[string]string{"HKC382400008": isrcLevelPlayer}},
		enrichKey("Post Malone", "Sunflower", "X"): {ISRCs: []string{"USUM71814888"}, ISRCLevels: map[string]string{"USUM71814888": isrcLevelVerified}},
	}))
	info := lbMeta(snapshot{Artist: "方大同", Title: "那沙漠里的水", Album: "梦想家", Remote: true}).AdditionalInfo
	if info["isrc"] != "HKC382400008" || info["recording_mbid"] != "c263de6a" {
		t.Errorf("应当带 isrc 和 recording_mbid: %v %v", info["isrc"], info["recording_mbid"])
	}
	info = lbMeta(snapshot{Artist: "Post Malone", Title: "Sunflower", Album: "X", Remote: true}).AdditionalInfo
	if _, has := info["recording_mbid"]; info["isrc"] != "USUM71814888" || has {
		t.Errorf("一号多录音的只报 isrc: %v", info)
	}
}
