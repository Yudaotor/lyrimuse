package main

import (
	"encoding/json"
	"fmt"
	"maps"
	"math/rand"
	"slices"
	"strings"
	"testing"
)

// 建好之后随便改、去掉、新增写法,两头查出来的都跟照着最新内容重建的一样;拷贝出来的那份改了不影响原来的。
func TestSongTermIndexMatchesRebuild(t *testing.T) {
	r := rand.New(rand.NewSource(1))
	variant := func(k string) songVariant {
		v := songVariant{key: k, family: fmt.Sprint("f", r.Intn(6)), primary: fmt.Sprint("a", r.Intn(4))}
		for range r.Intn(3) {
			v.ids = append(v.ids, songGradedID{ns: songIDISRC, id: fmt.Sprint("i", r.Intn(8))})
		}
		return v
	}
	build := func(m map[string]songVariant) *songTermIndex {
		var vs []songVariant
		for _, k := range songSortedKeys(m) {
			vs = append(vs, m[k])
		}
		return newSongTermIndex(vs)
	}
	shape := func(x *songTermIndex) (map[string][]songTerm, map[songTerm][]string) {
		terms, keys := map[string][]songTerm{}, map[songTerm][]string{}
		for i := range 40 {
			k := fmt.Sprintf("k%02d", i)
			if ts := x.termsOf(k); len(ts) > 0 {
				terms[k] = ts
				for _, t := range ts {
					keys[t] = songSortedCopy(x.keysOf(t))
				}
			}
		}
		return terms, keys
	}
	same := func(when string, got, want *songTermIndex) {
		t.Helper()
		gt, gk := shape(got)
		wt, wk := shape(want)
		if !maps.EqualFunc(gt, wt, slices.Equal[[]songTerm]) || !maps.EqualFunc(gk, wk, slices.Equal[[]string]) {
			t.Fatalf("%s: 跟重建的不一样\n得到 %v\n应为 %v", when, gk, wk)
		}
	}
	live := map[string]songVariant{}
	for i := range 25 {
		k := fmt.Sprintf("k%02d", i)
		live[k] = variant(k)
	}
	x := build(live)
	origin, before := x, maps.Clone(live)
	for step := range 300 {
		if step%50 == 0 {
			x = x.clone()
		}
		k := fmt.Sprintf("k%02d", r.Intn(40))
		if r.Intn(4) == 0 {
			delete(live, k)
			x.set(k, nil)
		} else {
			v := variant(k)
			live[k] = v
			x.set(k, songEntityTerms(&v))
		}
		same(fmt.Sprint("第 ", step, " 步"), x, build(live))
	}
	same("原来那份", origin, build(before))
	if got := x.keysOf(songTermOf(songTermFamily, "没有的")); len(got) != 0 {
		t.Fatalf("没有的项查出了 %v", got)
	}
}

// 写出来跟按 map 写的逐字节一样,读回来不变。
func TestSongEntityIDSetWritesLikeMap(t *testing.T) {
	m := map[string][]songIDRecord{
		"qq_song": {{ID: "b", Level: "verified"}, {ID: "a", Level: "searched"}},
		"isrc":    {{ID: "TWK970300503", Level: "player"}},
		"apple_song": {{ID: "引号\"<&>\\\n\u2028\xff", Level: "x"}, {ID: "~!'", Level: ""},
			{ID: "<b>&", Level: "x"}, {ID: "坏\xff", Level: "x"}, {ID: "a\tb", Level: "x"}, {ID: `c\d`, Level: "x"}},
	}
	var set songEntityIDSet
	for _, ns := range []string{"qq_song", "isrc", "apple_song"} {
		for _, r := range m[ns] {
			set.add(ns, r)
		}
	}
	set = set.sorted()
	for ns := range m {
		slices.SortFunc(m[ns], func(a, b songIDRecord) int { return strings.Compare(a.ID, b.ID) })
	}
	want, err := json.Marshal(map[string]any{"ids": m})
	if err != nil {
		t.Fatal(err)
	}
	type rec struct {
		IDs songEntityIDSet `json:"ids,omitempty"`
	}
	got, err := json.Marshal(rec{set})
	if err != nil || string(got) != string(want) {
		t.Fatalf("err=%v\n得到 %s\n应为 %s", err, got, want)
	}
	var back rec
	if err := json.Unmarshal(got, &back); err != nil {
		t.Fatal(err)
	}
	if again, _ := json.Marshal(back); string(again) != string(want) {
		t.Fatalf("读回再写变了: %s", again)
	}
	if empty, _ := json.Marshal(rec{}); string(empty) != "{}" {
		t.Fatalf("没有 id 时不该写: %s", empty)
	}
}

// 同一写法带着两份同一个 id 时按级别高的算、也只算一条;不同命名空间里碰巧同号的 id 不连。
func TestSongEntityIDEdges(t *testing.T) {
	b := &songEdgeBuilder{seen: map[songEdgeKey]bool{}, drops: map[string]int{}, vs: []songVariant{
		{key: "a", ids: []songGradedID{{songIDISRC, "X", songIDSearched}, {songIDISRC, "X", songIDVerified}, {songIDSpotifyTrack, "7", songIDPlayer}}},
		{key: "b", ids: []songGradedID{{songIDISRC, "X", songIDVerified}, {songIDISRC, "X", songIDSearched}}},
		{key: "c", ids: []songGradedID{{songIDKKBOXSong, "7", songIDPlayer}}},
	}}
	b.idEdges()
	if want := []songEdge{{kind: songIDISRC, a: 0, b: 1, value: "X"}}; !slices.Equal(b.edges, want) {
		t.Errorf("边 %+v,应为 %+v", b.edges, want)
	}
	if len(b.drops) != 0 {
		t.Errorf("没有该挡下的: %v", b.drops)
	}
}
