package main

import (
	"encoding/json"
	"reflect"
	"testing"
	"unsafe"
)

// fillEntryField 给一个字段填上非零值;认不得的类型直接失败,新加这种类型的字段要在这里补。
func fillEntryField(t *testing.T, name string, v reflect.Value) {
	t.Helper()
	switch x := v.Addr().Interface().(type) {
	case *string:
		*x = "x-" + name
	case **string:
		s := "p-" + name
		*x = &s
	case *bool:
		*x = true
	case *bodyText:
		*x = bt("body-" + name)
	case *[]string:
		*x = []string{name}
	case *map[string]string:
		*x = map[string]string{name: "v"}
	case *map[string]int:
		*x = map[string]int{name: 3}
	case *map[string]json.RawMessage:
		*x = map[string]json.RawMessage{name: json.RawMessage("1")}
	case *map[string]playerLyricsAlt:
		*x = map[string]playerLyricsAlt{name: {}}
	case *map[string]shelvedTranslation:
		*x = map[string]shelvedTranslation{name: {}}
	case *map[string]reportedName:
		*x = map[string]reportedName{name: {}}
	case **lyricsDecision:
		*x = &lyricsDecision{Path: name}
	case *lyricsCreditRecord:
		*x = lyricsCreditRecord{By: name}
	case *lyricsRefetchRecord:
		*x = lyricsRefetchRecord{Item: name}
	default:
		switch v.Kind() {
		case reflect.Int, reflect.Int64:
			v.SetInt(7)
		case reflect.Uint8, reflect.Uint32:
			v.SetUint(7)
		case reflect.Float64:
			v.SetFloat(7.5)
		default:
			t.Fatalf("字段 %s 的类型 %s 不会填", name, v.Type())
		}
	}
}

// enrichEntry 加了字段、packEntry / unpack 没跟着加,存进缓存再取出来就丢了:一个字段一个字段地单独填,逐个核对。
func TestPackedEntryKeepsEveryField(t *testing.T) {
	rt := reflect.TypeFor[enrichEntry]()
	var full enrichEntry
	for i := range rt.NumField() {
		name := rt.Field(i).Name
		var e enrichEntry
		fillEntryField(t, name, reflect.ValueOf(&e).Elem().Field(i))
		fillEntryField(t, name, reflect.ValueOf(&full).Elem().Field(i))
		if got := packEntry(&e).unpack(); !reflect.DeepEqual(got, e) {
			t.Errorf("只填 %s:存进去再取出来不一样", name)
		}
	}
	if got := packEntry(&full).unpack(); !reflect.DeepEqual(got, full) {
		t.Error("字段全填:存进去再取出来不一样")
	}
	if got := packEntry(&enrichEntry{}).unpack(); !reflect.DeepEqual(got, enrichEntry{}) {
		t.Error("空条目:存进去再取出来不一样")
	}
	if unsafe.Sizeof(packedEntry{})*3 > unsafe.Sizeof(enrichEntry{}) {
		t.Errorf("packedEntry %d 字节,enrichEntry %d 字节:紧凑条目该小得多", unsafe.Sizeof(packedEntry{}), unsafe.Sizeof(enrichEntry{}))
	}
}

func TestEnrichMapBehavesLikeMap(t *testing.T) {
	var zero enrichMap
	if _, ok := zero.get("a"); ok || zero.has("a") || zero.size() != 0 || !zero.isNil() {
		t.Error("零值该是读得了的空表")
	}
	c := enrichMapOf(map[string]enrichEntry{"b": {TS: 2}, "a": {TS: 1, KKBOXURL: "k"}})
	shared, snap := c, c.clone()
	e := c.at("a")
	e.TS = 9
	c.set("a", e)
	c.del("b")
	if shared.at("a").TS != 9 || shared.has("b") {
		t.Error("赋值出来的该是同一张表")
	}
	if snap.at("a").TS != 1 || !snap.has("b") || snap.at("a").KKBOXURL != "k" {
		t.Error("快照不该跟着之后的改动变")
	}
	c.set("c", enrichEntry{TS: 3})
	n := 0
	for k := range c.all() {
		c.del(k)
		n++
	}
	if n != 2 || c.size() != 0 {
		t.Errorf("边走边删:走了 %d 条、剩 %d 条", n, c.size())
	}
	plain := map[string]enrichEntry{"z": {TS: 1}, "a<b": {TS: 2, Song: "s"}}
	want, _ := json.Marshal(plain)
	got, err := json.Marshal(enrichMapOf(plain))
	if err != nil || string(got) != string(want) {
		t.Errorf("写成 JSON 跟普通 map 不一样:%v\n%s\n%s", err, got, want)
	}
	var back enrichMap
	if err := json.Unmarshal(got, &back); err != nil || back.size() != 2 || back.at("a<b").Song != "s" {
		t.Errorf("读回来不对:%v %d", err, back.size())
	}
}
