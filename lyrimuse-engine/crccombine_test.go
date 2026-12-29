package main

import (
	"hash/crc32"
	"math/rand/v2"
	"testing"
)

// 几段合成的校验值跟整段直接算的逐位相同:空段、单字节、跨过各级查表边界的长度都要对。
func TestCRCSeqMatchesHashCRC32(t *testing.T) {
	r := rand.New(rand.NewPCG(1, 2))
	random := func(n int) string {
		b := make([]byte, n)
		for i := range b {
			b[i] = byte(r.UintN(256))
		}
		return string(b)
	}
	sizes := []int{0, 1, 2, 7, 8, 255, 256, 257, 4095, 65535, 65536, 65537, 1<<20 + 3}
	for _, a := range sizes {
		for _, b := range sizes {
			x, y := random(a), random(b)
			var seq crcSeq
			seq.add(crcPieceOf(x))
			seq.byte(0)
			seq.add(crcPieceOf(y))
			seq.str("尾")
			if want := crc32.ChecksumIEEE([]byte(x + "\x00" + y + "尾")); uint32(seq) != want {
				t.Fatalf("长度 %d + %d:合成 %08x,直接算 %08x", a, b, uint32(seq), want)
			}
		}
	}
	for range 300 {
		var seq crcSeq
		whole := ""
		for range r.IntN(6) {
			s := random(r.IntN(900))
			whole += s
			seq.add(crcPieceOf(s))
		}
		if want := crc32.ChecksumIEEE([]byte(whole)); uint32(seq) != want {
			t.Fatalf("%d 字节:合成 %08x,直接算 %08x", len(whole), uint32(seq), want)
		}
	}
}
