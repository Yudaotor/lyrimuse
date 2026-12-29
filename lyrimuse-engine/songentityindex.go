package main

import (
	"cmp"
	"encoding/json"
	"maps"
	"slices"
	"sort"
)

// songTermIndex:索引项 → 写法、写法 → 索引项,两头都要查。建表那一刻的整份排成几个数组(keys 升序),之后改过的写法另记在
// changed、added,数组不动:大库有十几万对,每一项各挂一个切片要多占几倍内存,每次增量前也得整张拷一遍。见 18 章决策 93。
type songTermIndex struct {
	keys  []string
	start []uint32   // keys[i] 的索引项是 flat[start[i]:start[i+1]]
	flat  []songTerm // 每条写法的各项(升序)
	terms []songTerm // 全部项,升序;terms[j] 属于 keys[of[j]]
	of    []uint32

	changed map[string][]songTerm // 建好之后改过的写法现在的索引项,空的是去掉了;盖过数组里的
	added   map[songTerm][]string // changed 里各项 → 写法。切片只换新、不原地改(clone 出来的那份共用它们)
}

// newSongTermIndex:vs 按键升序。
func newSongTermIndex(vs []songVariant) *songTermIndex {
	x := &songTermIndex{keys: make([]string, len(vs)), start: make([]uint32, len(vs)+1),
		changed: map[string][]songTerm{}, added: map[songTerm][]string{}}
	for i := range vs {
		x.keys[i] = vs[i].key
		x.flat = append(x.flat, songEntityTerms(&vs[i])...)
		x.start[i+1] = uint32(len(x.flat))
	}
	x.flat = slices.Clip(x.flat)
	type ref struct {
		t songTerm
		i uint32
	}
	refs := make([]ref, 0, len(x.flat))
	for i := range x.keys {
		for _, t := range x.flat[x.start[i]:x.start[i+1]] {
			refs = append(refs, ref{t, uint32(i)})
		}
	}
	slices.SortFunc(refs, func(a, b ref) int { return cmp.Or(cmp.Compare(a.t, b.t), cmp.Compare(a.i, b.i)) })
	x.terms, x.of = make([]songTerm, len(refs)), make([]uint32, len(refs))
	for j, r := range refs {
		x.terms[j], x.of[j] = r.t, r.i
	}
	return x
}

// termsOf:写法 key 现在的索引项。
func (x *songTermIndex) termsOf(key string) []songTerm {
	if ts, ok := x.changed[key]; ok {
		return ts
	}
	if i, ok := slices.BinarySearch(x.keys, key); ok {
		return x.flat[x.start[i]:x.start[i+1]]
	}
	return nil
}

// keysOf:有索引项 t 的写法,不分先后。
func (x *songTermIndex) keysOf(t songTerm) []string {
	out := slices.Clone(x.added[t])
	for j, _ := slices.BinarySearch(x.terms, t); j < len(x.terms) && x.terms[j] == t; j++ {
		k := x.keys[x.of[j]]
		if _, ok := x.changed[k]; !ok {
			out = append(out, k)
		}
	}
	return out
}

// set:写法 key 的索引项换成 terms,空的是去掉它。
func (x *songTermIndex) set(key string, terms []songTerm) {
	for _, t := range x.changed[key] {
		ks := slices.DeleteFunc(slices.Clone(x.added[t]), func(k string) bool { return k == key })
		if len(ks) == 0 {
			delete(x.added, t)
		} else {
			x.added[t] = ks
		}
	}
	x.changed[key] = terms
	for _, t := range terms {
		x.added[t] = append(slices.Clip(x.added[t]), key)
	}
}

// clone:一份可以独立改的拷贝,数组共用。
func (x *songTermIndex) clone() *songTermIndex {
	c := *x
	c.changed, c.added = maps.Clone(x.changed), maps.Clone(x.added)
	return &c
}

// songEntityIDSet:一个实体的各种 id,按 ns 升序。写出来的 JSON 是 ns → 清单的对象,跟 map 写的逐字节一样;每个实体各留一张
// map 时大库光空槽就占十来 MB。
type songEntityIDSet []songIDGroup

type songIDGroup struct {
	ns  string
	ids []songIDRecord
}

// add 往 ns 那一组末尾加一个。
func (s *songEntityIDSet) add(ns string, r songIDRecord) {
	i, ok := slices.BinarySearchFunc(*s, ns, func(g songIDGroup, ns string) int { return cmp.Compare(g.ns, ns) })
	if !ok {
		*s = slices.Insert(*s, i, songIDGroup{ns: ns})
	}
	(*s)[i].ids = append((*s)[i].ids, r)
}

// sorted:每一组按 id 排好,多出来的容量还掉。
func (s songEntityIDSet) sorted() songEntityIDSet {
	for i := range s {
		ids := slices.Clip(slices.Clone(s[i].ids))
		sort.Slice(ids, func(a, b int) bool { return ids[a].ID < ids[b].ID })
		s[i].ids = ids
	}
	return slices.Clip(slices.Clone(s))
}

func (s songEntityIDSet) MarshalJSON() ([]byte, error) {
	out := []byte{'{'}
	for i, g := range s {
		if i > 0 {
			out = append(out, ',')
		}
		out = append(appendJSONText(out, g.ns), ":["...)
		for j, r := range g.ids {
			if j > 0 {
				out = append(out, ',')
			}
			out = append(appendJSONText(append(out, `{"id":`...), r.ID), `,"level":`...)
			out = append(appendJSONText(out, r.Level), '}')
		}
		out = append(out, ']')
	}
	return append(out, '}'), nil
}

// appendJSONText 接上 s 的 JSON 字符串。尖括号、& 不在这里转义:MarshalJSON 写出来的,encoding/json 会按它的设置再转一遍。
func appendJSONText(out []byte, s string) []byte {
	for i := 0; i < len(s); i++ {
		if c := s[i]; c < ' ' || c > '~' || c == '"' || c == '\\' {
			b, _ := json.Marshal(s) // 字符串不会编码失败
			return append(out, b...)
		}
	}
	return append(append(append(out, '"'), s...), '"')
}

func (s *songEntityIDSet) UnmarshalJSON(data []byte) error {
	var m map[string][]songIDRecord
	if err := json.Unmarshal(data, &m); err != nil {
		return err
	}
	*s = nil
	for _, ns := range songSortedKeys(m) {
		*s = append(*s, songIDGroup{ns: ns, ids: m[ns]})
	}
	return nil
}
