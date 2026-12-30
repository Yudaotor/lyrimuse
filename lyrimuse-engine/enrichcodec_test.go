package main

import (
	"fmt"
	"reflect"
	"strings"
	"testing"
	"unsafe"
)

// fillEverything 把 v 里每个字段(含没导出的、套在里面的)都填成非零值,n 让每处的值都不一样。
func fillEverything(t *testing.T, v reflect.Value, n *int) {
	t.Helper()
	if !v.CanSet() {
		v = reflect.NewAt(v.Type(), unsafe.Pointer(v.UnsafeAddr())).Elem()
	}
	*n++
	switch v.Kind() {
	case reflect.Bool:
		v.SetBool(true)
	case reflect.String:
		v.SetString(fmt.Sprintf("s%d", *n))
	case reflect.Int, reflect.Int64:
		v.SetInt(int64(-*n * 1000))
	case reflect.Uint8, reflect.Uint32:
		v.SetUint(uint64(*n % 250))
	case reflect.Float64:
		v.SetFloat(float64(*n) + 0.123)
	case reflect.Pointer:
		v.Set(reflect.New(v.Type().Elem()))
		fillEverything(t, v.Elem(), n)
	case reflect.Slice:
		if v.Type().Elem().Kind() == reflect.Uint8 {
			v.SetBytes([]byte(fmt.Sprintf(`"%d"`, *n)))
			return
		}
		v.Set(reflect.MakeSlice(v.Type(), 2, 2))
		for i := range 2 {
			fillEverything(t, v.Index(i), n)
		}
	case reflect.Map:
		v.Set(reflect.MakeMap(v.Type()))
		for range 2 {
			k, e := reflect.New(v.Type().Key()).Elem(), reflect.New(v.Type().Elem()).Elem()
			fillEverything(t, k, n)
			fillEverything(t, e, n)
			v.SetMapIndex(k, e)
		}
	case reflect.Struct:
		if v.Type() == reflect.TypeFor[bodyText]() {
			v.Set(reflect.ValueOf(bt(fmt.Sprintf("body-%d", *n))))
			return
		}
		for i := range v.NumField() {
			fillEverything(t, v.Field(i), n)
		}
	default:
		t.Fatalf("类型 %s 不会填", v.Type())
	}
}

func filledEntry(t *testing.T) enrichEntry {
	var e enrichEntry
	n := 0
	fillEverything(t, reflect.ValueOf(&e).Elem(), &n)
	e.partial = false
	return e
}

// 套在条目里的那些结构(判决、候选、署名、播放器词……)也一个字段都不许丢。
func TestEntryCodecKeepsNestedFields(t *testing.T) {
	want := filledEntry(t)
	if got := packEntry(&want).unpack(); !reflect.DeepEqual(got, want) {
		gv, wv := reflect.ValueOf(got), reflect.ValueOf(want)
		for i := range gv.NumField() {
			if g, w := fmt.Sprintf("%+v", gv.Field(i)), fmt.Sprintf("%+v", wv.Field(i)); g != w {
				t.Errorf("%s 存取不一致:\n%s\n%s", gv.Type().Field(i).Name, g, w)
			}
		}
		t.Fatal("存进去再取出来不一样")
	}
}

func TestEntryCodecEdgeValues(t *testing.T) {
	d := &lyricsDecision{Path: "p", Candidates: []lyricsDecisionCandidate{}, SourcesResponded: []string{}}
	long := strings.Repeat("长", 30000)
	for name, e := range map[string]enrichEntry{
		"空清单和 nil 分得开": {LyricsSourcesSeen: []string{}, LyricsSourcesEnabled: []string{}, ISRCs: []string{}, ISRCLevels: map[string]string{}, Players: nil},
		"两槽同一份":        {LyricsDecision: d, LyricsDecisionApplied: d},
		"只有生效的那槽":      {LyricsDecisionApplied: d},
		"跟封面同一条":       {CoverURL: "u", MotionCoverFor: "u", CoverSettled: "u", CoverSettleCheckFor: "u", PublicCoverFor: "u"},
		"跟封面不同":        {CoverURL: "u", MotionCoverFor: "v", CoverSettled: "w", CoverSettleCheckFor: "x", PublicCoverFor: "y"},
		"只有后几组":        {LyricsSearchTitle: "t", YouTubeMusicMV: true},
		"负数和极值":        {LyricsScore: -1, TS: -1 << 63, LyricsFillTS: 1<<63 - 1, BodyCRC: 1<<32 - 1, DurationSecs: -0.5},
		"很长的文字":        {Song: long, CoverSource: long, LyricsSourcesEnabled: []string{long}, LyricsSourcesSeen: []string{long, ""}},
		"清单里有空串":       {LyricsSourcesEnabled: []string{"", "a\x00b"}, LyricsSourcesSkipped: []string{"a", "b"}},
		"清单项里有分隔符":     {LyricsSourcesEnabled: []string{"m", "n"}, LyricsSourcesSkipped: []string{"m\x00n"}},
	} {
		got := packEntry(&e).unpack()
		if !reflect.DeepEqual(got, e) {
			t.Errorf("%s:存进去再取出来不一样", name)
		}
		if (e.LyricsDecision == e.LyricsDecisionApplied) != (got.LyricsDecision == got.LyricsDecisionApplied) {
			t.Errorf("%s:两槽是不是同一个对象要照旧", name)
		}
	}
}

// 短串表满了照原文存,一个字都不丢。
func TestEntryCodecNamesOverflow(t *testing.T) {
	for i := range len(entryNames.text) + 50 {
		s := fmt.Sprintf("overflow-%d", i)
		e := enrichEntry{CoverSource: s, LyricsSourcesSkipped: []string{s, "x"}, LyricsSourcesSeen: []string{s}}
		if got := packEntry(&e).unpack(); !reflect.DeepEqual(got, e) {
			t.Fatalf("第 %d 个短串存取不一致: %+v", i, got)
		}
	}
}

func TestEnrichMapBriefLeavesOnlyScalars(t *testing.T) {
	full := filledEntry(t)
	c := enrichMapOf(map[string]enrichEntry{"k": full})
	want := full
	v := reflect.ValueOf(&want).Elem()
	for i := range v.NumField() {
		f := v.Field(i)
		if !v.Type().Field(i).IsExported() {
			continue
		}
		if briefSkips(f.Type()) {
			f.SetZero()
		}
	}
	want.partial = true
	for _, got := range c.brief() {
		if !reflect.DeepEqual(got, want) {
			t.Errorf("标量字段要跟完整的一样,清单、表、判决都是空:\n%+v\n%+v", got, want)
		}
		func() {
			defer func() {
				if recover() == nil {
					t.Error("不完整的条目写回主缓存必须被挡住")
				}
			}()
			c.set("k", got)
		}()
	}
	if !reflect.DeepEqual(c.at("k"), full) {
		t.Error("原来那条不该动")
	}
}

func TestEnrichMapMatching(t *testing.T) {
	c := enrichMapOf(map[string]enrichEntry{"a|1": {TS: 1, Players: []string{"p"}}, "a|2": {TS: 2}, "b|1": {TS: 3}})
	got := map[string]enrichEntry{}
	for k, e := range c.matching(func(k string) bool { return strings.HasPrefix(k, "a|") }) {
		got[k] = e
	}
	if want := map[string]enrichEntry{"a|1": c.at("a|1"), "a|2": c.at("a|2")}; !reflect.DeepEqual(got, want) {
		t.Errorf("得到 %v", got)
	}
}
