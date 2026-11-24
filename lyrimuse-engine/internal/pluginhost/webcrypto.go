package pluginhost

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/hex"
	"hash"
	"math/big"

	"github.com/dop251/goja"
)

// Web Crypto 的那个子集(crypto.getRandomValues / randomUUID,crypto.subtle 的 digest、HMAC、AES-GCM / CBC / CTR)
// 落到 Go 标准库上的部分。参数的形状、算法名、密钥对象、用途的核对都在 prelude.js 里;这里的函数只做计算,
// 失败时返回脚本里该抛的错误的名字(字符串),成功时返回 ArrayBuffer 或布尔值。见 09 章决策 411。

const (
	errNotSupported = "NotSupportedError"
	errOperation    = "OperationError"
	errData         = "DataError"
)

// cryptoChunk:摘要、HMAC、AES 一次喂多少字节。每一块之间问一次脚本是不是已经被打断。
const cryptoChunk = 1 << 20

func newHash(name string) func() hash.Hash {
	switch name {
	case "SHA-1":
		return sha1.New
	case "SHA-256":
		return sha256.New
	case "SHA-384":
		return sha512.New384
	case "SHA-512":
		return sha512.New
	}
	return nil
}

// writeChunked 把 data 一块一块写进 h;中途 aborted 了返回 false。
func writeChunked(h hash.Hash, data []byte, aborted func() bool) bool {
	for len(data) > 0 {
		if aborted() {
			return false
		}
		n := min(len(data), cryptoChunk)
		h.Write(data[:n])
		data = data[n:]
	}
	return true
}

// aesGCM 是 AES-GCM 的加解密。标准库的 GCM 不能同时换 iv 长度和 tag 长度:iv 是 12 字节时 tag 可以取 96 到 128 位,
// iv 是别的长度时 tag 只能是 128 位;别的组合返回 errNotSupported。
func aesGCM(encrypt bool, key, iv, additional []byte, tagBits int, data []byte) ([]byte, string) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, errData
	}
	if len(iv) == 0 {
		return nil, errOperation
	}
	var aead cipher.AEAD
	switch {
	case len(iv) == 12 && tagBits >= 96 && tagBits <= 128 && tagBits%8 == 0:
		aead, err = cipher.NewGCMWithTagSize(block, tagBits/8)
	case tagBits == 128:
		aead, err = cipher.NewGCMWithNonceSize(block, len(iv))
	default:
		return nil, errNotSupported
	}
	if err != nil {
		return nil, errOperation
	}
	if encrypt {
		return aead.Seal(nil, iv, data, additional), ""
	}
	plain, err := aead.Open(nil, iv, data, additional)
	if err != nil {
		return nil, errOperation
	}
	return plain, ""
}

// aesCBC 是 AES-CBC 的加解密,填充是 PKCS#7。解密时长度不是整块、填充不对都返回 errOperation。
func aesCBC(encrypt bool, key, iv, data []byte, aborted func() bool) ([]byte, string) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, errData
	}
	if len(iv) != aes.BlockSize {
		return nil, errOperation
	}
	if encrypt {
		pad := aes.BlockSize - len(data)%aes.BlockSize
		out := make([]byte, len(data)+pad)
		copy(out, data)
		for i := len(data); i < len(out); i++ {
			out[i] = byte(pad)
		}
		if !cryptBlocksChunked(cipher.NewCBCEncrypter(block, iv), out, aborted) {
			return nil, errOperation
		}
		return out, ""
	}
	if len(data) == 0 || len(data)%aes.BlockSize != 0 {
		return nil, errOperation
	}
	out := make([]byte, len(data))
	copy(out, data)
	if !cryptBlocksChunked(cipher.NewCBCDecrypter(block, iv), out, aborted) {
		return nil, errOperation
	}
	pad := int(out[len(out)-1])
	if pad == 0 || pad > aes.BlockSize {
		return nil, errOperation
	}
	for _, b := range out[len(out)-pad:] {
		if int(b) != pad {
			return nil, errOperation
		}
	}
	return out[:len(out)-pad], ""
}

func cryptBlocksChunked(mode cipher.BlockMode, buf []byte, aborted func() bool) bool {
	for len(buf) > 0 {
		if aborted() {
			return false
		}
		n := min(len(buf), cryptoChunk)
		mode.CryptBlocks(buf[:n], buf[:n])
		buf = buf[n:]
	}
	return true
}

// aesCTR 是 AES-CTR(加密和解密是同一个运算)。counter 是 16 字节的计数块,只有它最低的 lengthBits 位在计数、
// 满了从 0 再来,不进位到前面的那一段;标准库的 CTR 是整块 128 位一起进位,所以计数会绕回时分成两段各算各的。
// 数据的块数超过 2^lengthBits(计数会重复)返回 errOperation。lengthBits 由 prelude.js 核对过在 1 到 128 之间。
func aesCTR(key, counter []byte, lengthBits int, data []byte, aborted func() bool) ([]byte, string) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, errData
	}
	if len(counter) != aes.BlockSize {
		return nil, errOperation
	}
	blocks := new(big.Int).SetInt64(int64((len(data) + aes.BlockSize - 1) / aes.BlockSize))
	span := new(big.Int).Lsh(big.NewInt(1), uint(lengthBits))
	if blocks.Cmp(span) > 0 {
		return nil, errOperation
	}
	whole := new(big.Int).SetBytes(counter)
	low := new(big.Int).Mod(whole, span)
	// untilWrap:计数绕回 0 之前还能用几块。
	untilWrap := new(big.Int).Sub(span, low)
	out := make([]byte, len(data))
	first := len(data)
	if blocks.Cmp(untilWrap) > 0 {
		first = int(untilWrap.Int64()) * aes.BlockSize
	}
	if !xorKeyStreamChunked(cipher.NewCTR(block, counter), out[:first], data[:first], aborted) {
		return nil, errOperation
	}
	if first < len(data) {
		wrapped := make([]byte, aes.BlockSize)
		new(big.Int).Sub(whole, low).FillBytes(wrapped)
		if !xorKeyStreamChunked(cipher.NewCTR(block, wrapped), out[first:], data[first:], aborted) {
			return nil, errOperation
		}
	}
	return out, ""
}

func xorKeyStreamChunked(stream cipher.Stream, dst, src []byte, aborted func() bool) bool {
	for len(src) > 0 {
		if aborted() {
			return false
		}
		n := min(len(src), cryptoChunk)
		stream.XORKeyStream(dst[:n], src[:n])
		dst, src = dst[n:], src[n:]
	}
	return true
}

// installCryptoNatives 装 prelude.js 的 crypto 用的那几个函数。字节参数都是 Uint8Array(不复制)。
func installCryptoNatives(vm *goja.Runtime, native *goja.Object, lim limits, aborted func() bool) {
	bytesOf := func(v goja.Value) []byte {
		data, _ := v.Export().([]byte)
		return data
	}
	// done:成功交 ArrayBuffer,失败交错误的名字。
	done := func(out []byte, failure string) goja.Value {
		if failure != "" {
			return vm.ToValue(failure)
		}
		return vm.ToValue(vm.NewArrayBuffer(out))
	}
	native.Set("maxRandomBytes", lim.maxRandomBytes)
	// randomFill(bytes):一次最多填多少由 prelude.js 按 maxRandomBytes 拦。
	native.Set("randomFill", func(fc goja.FunctionCall) goja.Value {
		rand.Read(bytesOf(fc.Argument(0)))
		return goja.Undefined()
	})
	native.Set("randomUUID", func(goja.FunctionCall) goja.Value {
		var b [16]byte
		rand.Read(b[:])
		b[6] = b[6]&0x0f | 0x40
		b[8] = b[8]&0x3f | 0x80
		text := hex.EncodeToString(b[:])
		return vm.ToValue(text[:8] + "-" + text[8:12] + "-" + text[12:16] + "-" + text[16:20] + "-" + text[20:])
	})
	native.Set("digest", func(fc goja.FunctionCall) goja.Value {
		newH := newHash(fc.Argument(0).String())
		if newH == nil {
			return vm.ToValue(errNotSupported)
		}
		h := newH()
		if !writeChunked(h, bytesOf(fc.Argument(1)), aborted) {
			return vm.ToValue(errOperation)
		}
		return done(h.Sum(nil), "")
	})
	mac := func(fc goja.FunctionCall, dataAt int) ([]byte, string) {
		newH := newHash(fc.Argument(0).String())
		if newH == nil {
			return nil, errNotSupported
		}
		h := hmac.New(newH, bytesOf(fc.Argument(1)))
		if !writeChunked(h, bytesOf(fc.Argument(dataAt)), aborted) {
			return nil, errOperation
		}
		return h.Sum(nil), ""
	}
	// hmacSign(hash, key, data)
	native.Set("hmacSign", func(fc goja.FunctionCall) goja.Value {
		return done(mac(fc, 2))
	})
	// hmacVerify(hash, key, signature, data):比对用不看内容的定时比较。
	native.Set("hmacVerify", func(fc goja.FunctionCall) goja.Value {
		sum, failure := mac(fc, 3)
		if failure != "" {
			return vm.ToValue(failure)
		}
		return vm.ToValue(hmac.Equal(sum, bytesOf(fc.Argument(2))))
	})
	// aesGcm(encrypt, key, iv, additionalData 或 null, tagBits, data)
	native.Set("aesGcm", func(fc goja.FunctionCall) goja.Value {
		return done(aesGCM(fc.Argument(0).ToBoolean(), bytesOf(fc.Argument(1)), bytesOf(fc.Argument(2)), bytesOf(fc.Argument(3)),
			int(fc.Argument(4).ToInteger()), bytesOf(fc.Argument(5))))
	})
	// aesCbc(encrypt, key, iv, data)
	native.Set("aesCbc", func(fc goja.FunctionCall) goja.Value {
		return done(aesCBC(fc.Argument(0).ToBoolean(), bytesOf(fc.Argument(1)), bytesOf(fc.Argument(2)), bytesOf(fc.Argument(3)), aborted))
	})
	// aesCtr(key, counter, lengthBits, data)
	native.Set("aesCtr", func(fc goja.FunctionCall) goja.Value {
		return done(aesCTR(bytesOf(fc.Argument(0)), bytesOf(fc.Argument(1)), int(fc.Argument(2).ToInteger()), bytesOf(fc.Argument(3)), aborted))
	})
}
