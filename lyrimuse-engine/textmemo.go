package main

import (
	"hash/maphash"
	"sync"
	"unsafe"
)

// textMemo 按字符串记住算出来的字符串,给整库扫描里反复算的那几样用。见 15 章决策 231。
//
// 表里不留输入,只记它的摘要;结果接着放进整块的内存,表里记位置。几万条各存一个小字符串的话,它们散在临时对象中间,
// 把半空的内存块全钉住。摘要的种子每个进程一换,只在本进程里用。
//
// 只记纯函数的结果。记到 max 条整张清掉重来。
type textMemo struct {
	max    int
	mu     sync.RWMutex
	at     map[uint64]uint64 // 输入的摘要 → 结果在哪(textMemoAt),textMemoSame 是结果跟输入一样
	chunks [][]byte          // 每块写满就换下一块,写过的不再改
}

const (
	textMemoChunk = 32 << 10
	textMemoSame  = ^uint64(0)
	// 放不进一块、位置记不下的不记,每次现算。
	textMemoLongest = textMemoChunk
)

var textMemoSeed = maphash.MakeSeed()

func newTextMemo(limit int) *textMemo { return &textMemo{max: limit} }

// textMemoAt:第几块 32 位、块内起点 16 位、长度 16 位。
func textMemoAt(chunk, from, n int) uint64 { return uint64(chunk)<<32 | uint64(from)<<16 | uint64(n) }

func (m *textMemo) get(s string) (string, bool) {
	k := maphash.String(textMemoSeed, s)
	m.mu.RLock()
	defer m.mu.RUnlock()
	at, ok := m.at[k]
	if !ok {
		return "", false
	}
	if at == textMemoSame {
		return s, true
	}
	n := int(uint16(at))
	if n == 0 {
		return "", true
	}
	return unsafe.String(&m.chunks[at>>32][uint16(at>>16)], n), true
}

func (m *textMemo) put(s, value string) {
	if len(value) > textMemoLongest && value != s {
		return
	}
	k := maphash.String(textMemoSeed, s)
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.at == nil || len(m.at) >= m.max {
		m.at, m.chunks = map[uint64]uint64{}, nil
	}
	switch {
	case value == s:
		m.at[k] = textMemoSame
		return
	case value == "":
		m.at[k] = 0
		return
	}
	last := len(m.chunks) - 1
	if last < 0 || cap(m.chunks[last])-len(m.chunks[last]) < len(value) {
		m.chunks = append(m.chunks, make([]byte, 0, textMemoChunk))
		last++
	}
	from := len(m.chunks[last])
	m.chunks[last] = append(m.chunks[last], value...)
	m.at[k] = textMemoAt(last, from, len(value))
}

func (m *textMemo) size() int {
	m.mu.RLock()
	defer m.mu.RUnlock()
	return len(m.at)
}
