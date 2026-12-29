package main

import (
	"hash/crc32"
	"sync"
	"unsafe"
)

// 不重读内容算 CRC32(IEEE):crc(A+B) 只由 crc(A)、crc(B) 和 B 的长度决定。正文记着自己的校验值和长度(bodyText),
// 导出、存盘、读音那几处「几段拼起来的指纹」由各段合成,跟把整段文字喂给 hash/crc32 逐位相同。见 15 章决策 223。

// crcPiece 一段内容的校验值和字节数。
type crcPiece struct {
	crc uint32
	n   int
}

func crcPieceOf(s string) crcPiece {
	return crcPiece{crc: crc32.Update(0, crc32.IEEETable, unsafeBytes(s)), n: len(s)}
}

// crcSeq 依次接上各段之后的校验值。零值是空串的。
type crcSeq uint32

func (c *crcSeq) add(p crcPiece) {
	if p.n == 0 {
		return
	}
	*c = crcSeq(crcMultModP(crcShiftOp(p.n), uint32(*c)) ^ p.crc)
}

func (c *crcSeq) str(s string) {
	*c = crcSeq(crc32.Update(uint32(*c), crc32.IEEETable, unsafeBytes(s)))
}

// byte 接一个字节。直接查表:crc32.Update 的入参会逃逸,单个字节也要分配一次。
func (c *crcSeq) byte(b byte) {
	v := ^uint32(*c)
	*c = crcSeq(^(crc32.IEEETable[byte(v)^b] ^ v>>8))
}

// crcMultModP 两个多项式相乘再对 CRC32 的生成多项式取模(反射表示,最高位是 x^0)。
func crcMultModP(a, b uint32) uint32 {
	var p uint32
	for m := uint32(1) << 31; ; m >>= 1 {
		if a&m != 0 {
			p ^= b
			if a&(m-1) == 0 {
				return p
			}
		}
		if b&1 != 0 {
			b = b>>1 ^ crc32.IEEE
		} else {
			b >>= 1
		}
		if m == 1 {
			return p
		}
	}
}

// crcShiftTables[i][v] = x^(8·v·256^i) mod P:后面接 n 个字节时前半段校验值要乘的系数,按 n 的四个字节分段查表。
var crcShiftTables = sync.OnceValue(func() *[4][256]uint32 {
	var t [4][256]uint32
	step := uint32(1) << 23 // x^8
	for i := range t {
		t[i][0] = 1 << 31 // x^0
		for v := 1; v < 256; v++ {
			t[i][v] = crcMultModP(t[i][v-1], step)
		}
		step = crcMultModP(t[i][255], step)
	}
	return &t
})

func crcShiftOp(n int) uint32 {
	t := crcShiftTables()
	op := uint32(1) << 31
	for i := 0; n > 0; i, n = i+1, n>>8 {
		if v := n & 0xff; v != 0 {
			if op == 1<<31 {
				op = t[i&3][v]
			} else {
				op = crcMultModP(op, t[i&3][v])
			}
		}
	}
	return op
}

// unsafeBytes 把字符串当只读字节看,不拷贝。交出去的切片不能改写。
func unsafeBytes(s string) []byte {
	return unsafe.Slice(unsafe.StringData(s), len(s))
}
