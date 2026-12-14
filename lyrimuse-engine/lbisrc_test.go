package main

import (
	"context"
	neturl "net/url"
	"os"
	"reflect"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// 提交时按 ISRC 现查 MusicBrainz 录音(lbisrc.go)、写法查询在后台跑完、按别名重查(lbwritemode.go / lbalias.go)。

// withISRCLookup 换掉现查那一步,返回调用次数;补扫文件指到临时目录。
func withISRCLookup(t *testing.T, fn func(ctx context.Context, code string) (mbISRCRecord, bool)) *atomic.Int32 {
	t.Helper()
	t.Setenv("LYRIMUSE_CONFIG_DIR", t.TempDir())
	var calls atomic.Int32
	lbISRCBackoffTill.Store(0)
	saved := lbISRCLookup
	lbISRCLookup = func(ctx context.Context, code string) (mbISRCRecord, bool) {
		calls.Add(1)
		return fn(ctx, code)
	}
	t.Cleanup(func() {
		lbISRCInflightWG.Wait()
		lbISRCLookup = saved
		lbISRCBackoffTill.Store(0)
	})
	return &calls
}

func gemMeta() lbTrackMeta {
	return lbTrackMeta{ArtistName: "邓紫棋", TrackName: "多远都要在一起", ReleaseName: "新的心跳",
		AdditionalInfo: map[string]any{"submission_client": clientName, "isrc": "HKI111500001"}}
}

var gemRecord = mbISRCRecord{Recording: "rec-gem", Recordings: 1, Artists: []string{"art-gem"}}

// 补扫还没轮到的号:提交前现查,唯一命中的录音和它的署名歌手一起带上,结论并进补扫文件,下次不再问。智能、自定义档才查
// (原始档不联网,见 TestLBRawSkipsISRCAndStripsMBIDs)。
func TestLBSubmitLooksUpISRCRecording(t *testing.T) {
	calls := withISRCLookup(t, func(context.Context, string) (mbISRCRecord, bool) { return gemRecord, true })
	f := &fakeLBLookup{answer: func(string, string, string) map[string]any { return map[string]any{} }}
	cl := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchSmart)
	for i := range 2 {
		if err := cl.submit(context.Background(), "single", 1790000000+int64(i), gemMeta()); err != nil {
			t.Fatal(err)
		}
		got := f.lastSubmit(t).AdditionalInfo
		if got["recording_mbid"] != "rec-gem" || !reflect.DeepEqual(got["artist_mbids"], []any{"art-gem"}) {
			t.Fatalf("第 %d 次:应带 ISRC 唯一命中的录音和署名歌手,got %v", i+1, got)
		}
	}
	if n := calls.Load(); n != 1 {
		t.Fatalf("结论记进补扫文件后不再问,问了 %d 次", n)
	}
	if rec, known := mbRecordingRecord("HKI111500001"); !known || rec.Recording != "rec-gem" || rec.Checked == 0 {
		t.Fatalf("补扫文件里该有这个号的结论:%+v %v", rec, known)
	}
}

// 「原始」档按原样交、不联网(12 章决策 165、199):不按 ISRC 现查、不查写法,载荷里已有的 MBID(lbMeta 按补扫结论附的、
// 改档之前排进队列的)也去掉,isrc 照留;调用方的载荷不改。智能、自定义档照旧现查、附上。
func TestLBRawSkipsISRCAndStripsMBIDs(t *testing.T) {
	calls := withISRCLookup(t, func(context.Context, string) (mbISRCRecord, bool) { return gemRecord, true })
	f := &fakeLBLookup{answer: func(string, string, string) map[string]any { return map[string]any{} }}
	cl := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchRaw)
	tagged := gemMeta()
	tagged.AdditionalInfo["recording_mbid"] = "rec-cached"
	tagged.AdditionalInfo["artist_mbids"] = []string{"art-cached"}
	tagged.AdditionalInfo["release_mbid"] = "rel-cached"
	for i, meta := range []lbTrackMeta{gemMeta(), tagged} {
		for _, kind := range []string{"playing_now", "single"} {
			if err := cl.submit(context.Background(), kind, 1790000000+int64(i), meta); err != nil {
				t.Fatal(err)
			}
			got := f.lastSubmit(t).AdditionalInfo
			for _, k := range lbMBIDKeys {
				if _, ok := got[k]; ok {
					t.Fatalf("第 %d 条 %s:原始档不该带 %s:%v", i+1, kind, k, got)
				}
			}
			if got["isrc"] != "HKI111500001" || got["submission_client"] != clientName {
				t.Fatalf("第 %d 条 %s:isrc 等原有字段照留:%v", i+1, kind, got)
			}
		}
	}
	if n := calls.Load(); n != 0 {
		t.Fatalf("原始档不该按 ISRC 现查,问了 %d 次", n)
	}
	if n := f.getCount(); n != 0 {
		t.Fatalf("原始档不该查写法,查了 %d 次", n)
	}
	if tagged.AdditionalInfo["recording_mbid"] != "rec-cached" {
		t.Fatal("不该改调用方的载荷(挂起、待重发队列里存的是原样)")
	}
	// 补交(lbImportItem)同一个口子。
	item := lbImportItem(listenLogLine{UTS: 1790000000, AR: "A", TI: "T"})
	if info := item["track_metadata"].(lbTrackMeta).AdditionalInfo; info["recording_mbid"] != nil {
		t.Fatalf("补交也不该带:%v", info)
	}
	if got := applyLBWriteMode(tagged).AdditionalInfo; got["recording_mbid"] != nil || got["release_mbid"] != nil || got["artist_mbids"] != nil {
		t.Fatalf("补交载荷带着 MBID 时也去掉:%v", got)
	}

	for _, tier := range []struct {
		name string
		set  func()
	}{
		{"智能", func() { withLBWriteMode(t, lastfmMatchSmart) }},
		{"自定义", func() { withLBCustom(t, true, true, false) }},
	} {
		tier.set()
		if err := cl.submit(context.Background(), "single", 1790000100, gemMeta()); err != nil {
			t.Fatal(err)
		}
		if got := f.lastSubmit(t).AdditionalInfo; got["recording_mbid"] != "rec-gem" || !reflect.DeepEqual(got["artist_mbids"], []any{"art-gem"}) {
			t.Fatalf("%s档照旧按 ISRC 附录音:%v", tier.name, got)
		}
	}
	if n := calls.Load(); n != 1 {
		t.Fatalf("智能档现查一次、结论进补扫文件,自定义档直接用,问了 %d 次", n)
	}
}

// 现查慢:提交只等 lbLookupBudget,按原样交;查询接着跑完写进文件,同一首随后的提交带上。
func TestLBSubmitISRCLookupOutlivesBudget(t *testing.T) {
	release := make(chan struct{})
	calls := withISRCLookup(t, func(ctx context.Context, _ string) (mbISRCRecord, bool) {
		select {
		case <-release:
			return gemRecord, true
		case <-ctx.Done():
			return mbISRCRecord{}, false
		}
	})
	f := &fakeLBLookup{answer: func(string, string, string) map[string]any { return map[string]any{} }}
	cl := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchSmart)
	saved := lbLookupTimeout
	lbLookupTimeout = 30 * time.Millisecond
	t.Cleanup(func() { lbLookupTimeout = saved })
	if err := cl.submit(context.Background(), "playing_now", 0, gemMeta()); err != nil {
		t.Fatal(err)
	}
	if got := f.lastSubmit(t).AdditionalInfo["recording_mbid"]; got != nil {
		t.Fatalf("没等到就按原样交,got %v", got)
	}
	close(release)
	lbISRCInflightWG.Wait()
	if err := cl.submit(context.Background(), "single", 1790000000, gemMeta()); err != nil {
		t.Fatal(err)
	}
	if got := f.lastSubmit(t).AdditionalInfo["recording_mbid"]; got != "rec-gem" {
		t.Fatalf("后台跑完的结论该用上,got %v", got)
	}
	if n := calls.Load(); n != 1 {
		t.Fatalf("同一个号只问一次,问了 %d 次", n)
	}
}

// 问不成(限速、断网):按原样交,退避期内别的号也不再问。
func TestLBSubmitISRCLookupFailureBacksOff(t *testing.T) {
	calls := withISRCLookup(t, func(context.Context, string) (mbISRCRecord, bool) { return mbISRCRecord{}, false })
	f := &fakeLBLookup{answer: func(string, string, string) map[string]any { return map[string]any{} }}
	cl := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchSmart)
	if err := cl.submit(context.Background(), "single", 1790000000, gemMeta()); err != nil {
		t.Fatal(err)
	}
	other := gemMeta()
	other.AdditionalInfo["isrc"] = "HKI111500002"
	if err := cl.submit(context.Background(), "single", 1790000001, other); err != nil {
		t.Fatal(err)
	}
	if n := calls.Load(); n != 1 {
		t.Fatalf("退避期内不再问,问了 %d 次", n)
	}
	if _, known := mbRecordingRecord("HKI111500001"); known {
		t.Fatal("问不成不该记结论")
	}
}

// 补录音:只在载荷没有 recording_mbid、或就是这条录音时补;署名歌手只在载荷还没有 artist_mbids 时补;一号多录音的不补。
func TestWithISRCRecording(t *testing.T) {
	t.Setenv("LYRIMUSE_CONFIG_DIR", t.TempDir())
	if err := writeMBRecordings(mbRecordingsPath(), map[string]mbISRCRecord{
		"HKI111500001": gemRecord,
		"USUM71814888": {Recordings: 2},
		"HKC382400008": {Recording: "rec-fang", Recordings: 1},
	}); err != nil {
		t.Fatal(err)
	}
	meta := func(isrc string, extra map[string]any) lbTrackMeta {
		info := map[string]any{"isrc": isrc}
		for k, v := range extra {
			info[k] = v
		}
		return lbTrackMeta{ArtistName: "A", TrackName: "T", AdditionalInfo: info}
	}
	cases := []struct {
		name        string
		in          lbTrackMeta
		rec, artist any
	}{
		{"没有录音", meta("HKI111500001", nil), "rec-gem", []string{"art-gem"}},
		{"同一条录音补歌手", meta("HKI111500001", map[string]any{"recording_mbid": "rec-gem"}), "rec-gem", []string{"art-gem"}},
		{"别的录音不动", meta("HKI111500001", map[string]any{"recording_mbid": "rec-other"}), "rec-other", nil},
		{"已有歌手不换", meta("HKI111500001", map[string]any{"artist_mbids": []string{"x"}}), "rec-gem", []string{"x"}},
		{"一号多录音", meta("USUM71814888", nil), nil, nil},
		{"旧条目没署名", meta("HKC382400008", nil), "rec-fang", nil},
		{"没问过", meta("XXX000000000", nil), nil, nil},
	}
	for _, c := range cases {
		before := len(c.in.AdditionalInfo)
		got := withISRCRecording(c.in).AdditionalInfo
		if got["recording_mbid"] != c.rec || !reflect.DeepEqual(got["artist_mbids"], c.artist) {
			t.Errorf("%s:got %v / %v", c.name, got["recording_mbid"], got["artist_mbids"])
		}
		if len(c.in.AdditionalInfo) != before {
			t.Errorf("%s:改了入参", c.name)
		}
	}
}

// 补扫写回时并进盘上有、手上没有的号:提交时现查刚写进去的结论不会被补扫那份旧表冲掉。
func TestSaveMBRecordingsMergedKeepsLiveEntries(t *testing.T) {
	t.Setenv("LYRIMUSE_CONFIG_DIR", t.TempDir())
	have := map[string]mbISRCRecord{"A": {Recordings: 0, Checked: 1}}
	if err := storeMBRecording("LIVE", gemRecord); err != nil {
		t.Fatal(err)
	}
	if err := saveMBRecordingsMerged(mbRecordingsPath(), have); err != nil {
		t.Fatal(err)
	}
	got := readMBRecordings(mbRecordingsPath())
	if _, ok := got["A"]; !ok || got["LIVE"].Recording != "rec-gem" {
		t.Fatalf("两边都该留着:%v", got)
	}
}

// 按 ISRC 问 MusicBrainz:带署名,唯一命中时记下署名歌手;一号多录音的不记录音也不记歌手。
func TestLookupMBRecordingKeepsArtistCredits(t *testing.T) {
	one := `{"recordings":[{"id":"rec-gem","artist-credit":[{"artist":{"id":"art-gem"}},{"artist":{"id":"art-2"}}]}]}`
	two := `{"recordings":[{"id":"r1","artist-credit":[{"artist":{"id":"a1"}}]},{"id":"r2","artist-credit":[{"artist":{"id":"a2"}}]}]}`
	calls := withFakeMBFetch(t, func(url string) ([]byte, error) {
		if strings.Contains(url, "HKI111500001") {
			return []byte(one), nil
		}
		return []byte(two), nil
	})
	rec, ok := lookupMBRecording(context.Background(), "HKI111500001")
	if !ok || rec.Recording != "rec-gem" || rec.Recordings != 1 || !reflect.DeepEqual(rec.Artists, []string{"art-gem", "art-2"}) {
		t.Fatalf("唯一命中:%+v %v", rec, ok)
	}
	rec, ok = lookupMBRecording(context.Background(), "USUM71814888")
	if !ok || rec.Recording != "" || rec.Recordings != 2 || rec.Artists != nil {
		t.Fatalf("一号多录音:%+v %v", rec, ok)
	}
	if !strings.Contains((*calls)[0], "inc=artist-credits") {
		t.Fatalf("要带署名:%s", (*calls)[0])
	}
}

// 署名写法:只认曲名对得上、分数够的录音;署名各不相同的不猜。
func TestMBAliasCreditFrom(t *testing.T) {
	rec := func(title string, score int, credits ...string) string {
		parts := make([]string, 0, len(credits))
		for _, c := range credits {
			parts = append(parts, `{"name":"`+c+`","joinphrase":""}`)
		}
		return `{"title":"` + title + `","score":` + strconv.Itoa(score) + `,"artist-credit":[` + strings.Join(parts, ",") + `]}`
	}
	body := func(recs ...string) []byte { return []byte(`{"recordings":[` + strings.Join(recs, ",") + `]}`) }
	cases := []struct {
		name string
		body []byte
		want string
	}{
		{"繁体曲名", body(rec("多遠都要在一起", 100, "G.E.M."), rec("多遠都要在一起", 95, "G.E.M.")), "G.E.M."},
		{"曲名对不上的不算", body(rec("另一首", 100, "别人"), rec("多远都要在一起", 100, "G.E.M.")), "G.E.M."},
		{"分数不够的不算", body(rec("多远都要在一起", 50, "别人"), rec("多远都要在一起", 100, "G.E.M.")), "G.E.M."},
		{"署名不同不猜", body(rec("多远都要在一起", 100, "G.E.M."), rec("多远都要在一起", 100, "翻唱者")), ""},
		{"没有", body(), ""},
	}
	for _, c := range cases {
		got, ok := mbAliasCreditFrom(c.body, "多远都要在一起")
		if got != c.want || ok != (c.want != "") {
			t.Errorf("%s:got %q %v", c.name, got, ok)
		}
	}
	if got, _ := mbAliasCreditFrom([]byte(`{"recordings":[{"title":"T","score":100,"artist-credit":[{"name":"A","joinphrase":" & "},{"name":"B","joinphrase":""}]}]}`), "T"); got != "A & B" {
		t.Errorf("合作署名按连接词拼:%q", got)
	}
}

// 别名重查:原样歌手查不到时按 MusicBrainz 署名写法再查一次,结论记在原样那一条下;署名就是原样写法的不重查。
func TestLBLookupRetriesWithAliasCredit(t *testing.T) {
	var mu sync.Mutex
	var artists []string
	f := &fakeLBLookup{answer: func(artist, recording, _ string) map[string]any {
		mu.Lock()
		artists = append(artists, artist)
		mu.Unlock()
		if artist != "G.E.M." || normLoose(recording) != normLoose("多远都要在一起") {
			return map[string]any{}
		}
		return map[string]any{"artist_credit_name": "G.E.M.", "artist_mbids": []string{"art-gem"}, "recording_mbid": "rec-gem",
			"recording_name": "多遠都要在一起", "release_mbid": "rel-gem", "release_name": "新的心跳"}
	}}
	cl := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchSmart)
	var aliasCalls atomic.Int32
	credit := "G.E.M."
	saved := lbAliasCredit
	lbAliasCredit = func(context.Context, string, string) (string, bool) {
		aliasCalls.Add(1)
		return credit, true
	}
	t.Cleanup(func() { lbAliasCredit = saved })
	meta := gemMeta()
	delete(meta.AdditionalInfo, "isrc")
	if err := cl.submit(context.Background(), "single", 1790000000, meta); err != nil {
		t.Fatal(err)
	}
	got := f.lastSubmit(t)
	if got.AdditionalInfo["recording_mbid"] != "rec-gem" || got.AdditionalInfo["release_mbid"] != "rel-gem" || got.ArtistName != "邓紫棋" {
		t.Fatalf("按署名写法查到的该用上、歌手照原样:%+v", got)
	}
	if !reflect.DeepEqual(artists, []string{"邓紫棋", "G.E.M."}) {
		t.Fatalf("先原样再署名:%v", artists)
	}

	resetLBLookupForTest(t)
	artists, credit = nil, "鄧紫棋"
	if err := cl.submit(context.Background(), "single", 1790000001, meta); err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(artists, []string{"邓紫棋"}) || f.lastSubmit(t).AdditionalInfo["recording_mbid"] != nil {
		t.Fatalf("署名就是原样写法(繁简不算差别)不重查:%v", artists)
	}
	if n := aliasCalls.Load(); n != 2 {
		t.Fatalf("每次查不到问一次署名,问了 %d 次", n)
	}
}

// 查询慢过 lbLookupTimeout:提交按原样交、不记退避;查询在后台跑完放进缓存,同一首随后的提交用上。
func TestLBLookupOutlivesSubmitBudget(t *testing.T) {
	f := &fakeLBLookup{answer: eason, delay: 150 * time.Millisecond}
	cl := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchSmart)
	saved := lbLookupTimeout
	lbLookupTimeout = 20 * time.Millisecond
	t.Cleanup(func() { lbLookupTimeout = saved })
	if err := cl.submit(context.Background(), "playing_now", 0, easonMeta()); err != nil {
		t.Fatal(err)
	}
	if got := f.lastSubmit(t).AdditionalInfo["recording_mbid"]; got != nil {
		t.Fatalf("没等到按原样交:%v", got)
	}
	if lbLookupBackingOff() {
		t.Fatal("只是没等到,不算出错")
	}
	lbLookupInflightWG.Wait()
	if err := cl.submit(context.Background(), "single", 1790000000, easonMeta()); err != nil {
		t.Fatal(err)
	}
	if got := f.lastSubmit(t).AdditionalInfo["recording_mbid"]; got != "rec-1" {
		t.Fatalf("后台查完的结论该用上:%v", got)
	}
	if n := f.getCount(); n != 1 {
		t.Fatalf("查了 %d 次", n)
	}
}

// 载荷已经带了 recording_mbid(补扫有结论)的不现查。
func TestLBSubmitSkipsISRCLookupWithRecording(t *testing.T) {
	calls := withISRCLookup(t, func(context.Context, string) (mbISRCRecord, bool) { return gemRecord, true })
	f := &fakeLBLookup{answer: func(string, string, string) map[string]any { return map[string]any{} }}
	cl := newWriteModeClient(t, f)
	withLBWriteMode(t, lastfmMatchSmart)
	meta := gemMeta()
	meta.AdditionalInfo["recording_mbid"] = "rec-known"
	if err := cl.submit(context.Background(), "single", 1790000000, meta); err != nil {
		t.Fatal(err)
	}
	if n := calls.Load(); n != 0 || f.lastSubmit(t).AdditionalInfo["recording_mbid"] != "rec-known" {
		t.Fatalf("已有录音不该现查:问了 %d 次", n)
	}
}

// 补扫文件按路径记忆:换了目录(测试、-config 排查实例),大小和修改时刻碰巧一样也重读。
func TestMBRecordingRecordMemoKeyedByPath(t *testing.T) {
	stamp := time.Unix(1790000000, 0)
	write := func(rec string) {
		t.Helper()
		t.Setenv("LYRIMUSE_CONFIG_DIR", t.TempDir())
		if err := writeMBRecordings(mbRecordingsPath(), map[string]mbISRCRecord{"HKI111500001": {Recording: rec, Recordings: 1}}); err != nil {
			t.Fatal(err)
		}
		if err := os.Chtimes(mbRecordingsPath(), stamp, stamp); err != nil {
			t.Fatal(err)
		}
	}
	write("rec-aaaa")
	if got := mbRecordingForISRC("HKI111500001"); got != "rec-aaaa" {
		t.Fatalf("got %q", got)
	}
	write("rec-bbbb")
	if got := mbRecordingForISRC("HKI111500001"); got != "rec-bbbb" {
		t.Fatalf("换了目录要重读,got %q", got)
	}
}

// 署名检索用 artistname(连歌手别名一起比),不是只比署名串的 artist。
func TestMBAliasCreditQueriesArtistName(t *testing.T) {
	calls := withFakeMBFetch(t, func(string) ([]byte, error) {
		return []byte(`{"recordings":[{"title":"多遠都要在一起","score":100,"artist-credit":[{"name":"G.E.M.","joinphrase":""}]}]}`), nil
	})
	got, ok := mbAliasCredit(context.Background(), "邓紫棋", "多远都要在一起")
	if !ok || got != "G.E.M." {
		t.Fatalf("got %q %v", got, ok)
	}
	if u, _ := neturl.QueryUnescape((*calls)[0]); !strings.Contains(u, `artistname:"邓紫棋"`) {
		t.Fatalf("要按 artistname 检索:%s", u)
	}
}
