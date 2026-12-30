package main

import (
	"strconv"
	"strings"
	"sync"
	"testing"
)

func TestTextMemoReturnsWhatWasPut(t *testing.T) {
	m := newTextMemo(1 << 20)
	if _, ok := m.get("没记过"); ok {
		t.Fatal("没记过的不该有")
	}
	long := strings.Repeat("a", textMemoLongest+1)
	m.put("放不下的", long)
	if _, ok := m.get("放不下的"); ok {
		t.Error("放不进一块的不该记")
	}
	want := map[string]string{"原样": "原样", "空": "", "": "空的输入", "正好一块": long[1:], long: long}
	for i := range 20000 {
		want["键"+strconv.Itoa(i)] = strings.Repeat("值", i%7) + strconv.Itoa(i)
	}
	for k, v := range want {
		m.put(k, v)
	}
	for k, v := range want {
		if got, ok := m.get(k); !ok || got != v {
			t.Fatalf("get(%q) = %q %v,该是 %q", k, got, ok, v)
		}
	}
	if m.size() != len(want) {
		t.Errorf("记了 %d 条,该是 %d", m.size(), len(want))
	}
}

// 清掉重来之后,之前取走的结果还是原来的内容。
func TestTextMemoResetKeepsHandedOutValues(t *testing.T) {
	m := newTextMemo(100)
	m.put("a", "先取走的")
	got, _ := m.get("a")
	for i := range 5000 {
		m.put(strconv.Itoa(i), "后来的"+strconv.Itoa(i))
	}
	if got != "先取走的" {
		t.Errorf("取走的变成了 %q", got)
	}
	if m.size() > 100 {
		t.Errorf("超过上限,有 %d 条", m.size())
	}
	if _, ok := m.get("a"); ok {
		t.Error("清掉重来之后不该还有")
	}
}

func TestTextMemoConcurrent(t *testing.T) {
	m := newTextMemo(300)
	var wg sync.WaitGroup
	for range 8 {
		wg.Go(func() {
			for i := range 4000 {
				k := strconv.Itoa(i % 500)
				if v, ok := m.get(k); ok && v != "v"+k {
					t.Errorf("get(%s) = %s", k, v)
					return
				}
				m.put(k, "v"+k)
			}
		})
	}
	wg.Wait()
}
