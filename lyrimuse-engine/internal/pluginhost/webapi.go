package pluginhost

import (
	"encoding/base64"
	"strings"
	"unicode/utf8"

	"github.com/dop251/goja"
)

// installTextNatives 装 TextEncoder / TextDecoder / atob / btoa 和 ctx.fetch 搬字节用的那几个函数。
// 失败一律返回 null,由 prelude.js 抛出脚本里该看到的那种错误。aborted:脚本是不是已经被打断。
func installTextNatives(vm *goja.Runtime, native *goja.Object, aborted func() bool) {
	bytesOf := func(v goja.Value) []byte {
		if buffer, ok := v.Export().(goja.ArrayBuffer); ok {
			return buffer.Bytes()
		}
		return nil
	}
	native.Set("utf8Encode", func(fc goja.FunctionCall) goja.Value {
		return vm.ToValue(vm.NewArrayBuffer([]byte(fc.Argument(0).String())))
	})
	native.Set("utf8Decode", func(fc goja.FunctionCall) goja.Value {
		data := bytesOf(fc.Argument(0))
		fatal, ignoreBOM := fc.Argument(1).ToBoolean(), fc.Argument(2).ToBoolean()
		if !ignoreBOM && len(data) >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF {
			data = data[3:]
		}
		if utf8.Valid(data) {
			return vm.ToValue(string(data))
		}
		if fatal {
			return goja.Null()
		}
		return vm.ToValue(decodeUTF8Lossy(data))
	})
	// decodeText(encoding, bytes, fatal, ignoreBOM):UTF-8 之外的编码,bytes 是 Uint8Array(不复制)。
	native.Set("decodeText", func(fc goja.FunctionCall) goja.Value {
		data, _ := fc.Argument(1).Export().([]byte)
		text, ok := decodeText(fc.Argument(0).String(), data, fc.Argument(2).ToBoolean(), fc.Argument(3).ToBoolean(), aborted)
		if !ok {
			return goja.Null()
		}
		return vm.ToValue(text)
	})
	native.Set("base64Encode", func(fc goja.FunctionCall) goja.Value {
		return vm.ToValue(base64.StdEncoding.EncodeToString(bytesOf(fc.Argument(0))))
	})
	native.Set("base64Decode", func(fc goja.FunctionCall) goja.Value {
		data, ok := decodeForgivingBase64(fc.Argument(0).String())
		if !ok {
			return goja.Null()
		}
		return vm.ToValue(vm.NewArrayBuffer(data))
	})
	native.Set("atob", func(fc goja.FunctionCall) goja.Value {
		data, ok := decodeForgivingBase64(fc.Argument(0).String())
		if !ok {
			return goja.Null()
		}
		var binary strings.Builder
		binary.Grow(len(data))
		for _, b := range data {
			binary.WriteRune(rune(b))
		}
		return vm.ToValue(binary.String())
	})
	native.Set("btoa", func(fc goja.FunctionCall) goja.Value {
		text := fc.Argument(0).String()
		data := make([]byte, 0, len(text))
		for _, r := range text {
			if r > 0xFF {
				return goja.Null()
			}
			data = append(data, byte(r))
		}
		return vm.ToValue(base64.StdEncoding.EncodeToString(data))
	})
}

// decodeForgivingBase64 照 WHATWG 的 forgiving-base64 解:去掉 ASCII 空白,补位的等号可有可无,别的一律不认。
func decodeForgivingBase64(s string) ([]byte, bool) {
	s = strings.Map(func(r rune) rune {
		switch r {
		case ' ', '\t', '\n', '\f', '\r':
			return -1
		}
		return r
	}, s)
	if len(s)%4 == 0 {
		s = strings.TrimSuffix(s, "=")
		s = strings.TrimSuffix(s, "=")
	}
	if len(s)%4 == 1 {
		return nil, false
	}
	data, err := base64.RawStdEncoding.DecodeString(s)
	return data, err == nil
}

// decodeUTF8Lossy 照 WHATWG 的 UTF-8 解码器把不合法的字节换成 U+FFFD:一段截断的多字节序列只换成一个,
// 不是每个字节各换一个。
func decodeUTF8Lossy(data []byte) string {
	var out strings.Builder
	out.Grow(len(data))
	for i := 0; i < len(data); {
		r, size := utf8.DecodeRune(data[i:])
		if r != utf8.RuneError || size > 1 {
			out.WriteRune(r)
			i += size
			continue
		}
		out.WriteRune(utf8.RuneError)
		i += invalidPrefixLen(data[i:])
	}
	return out.String()
}

// invalidPrefixLen:data 开头那段不合法序列里,能算作「某个合法序列的前缀」的最长一段有几个字节(至少 1)。
func invalidPrefixLen(data []byte) int {
	lead := data[0]
	var need int
	lower, upper := byte(0x80), byte(0xBF)
	switch {
	case lead >= 0xC2 && lead <= 0xDF:
		need = 1
	case lead >= 0xE0 && lead <= 0xEF:
		need = 2
		if lead == 0xE0 {
			lower = 0xA0
		} else if lead == 0xED {
			upper = 0x9F
		}
	case lead >= 0xF0 && lead <= 0xF4:
		need = 3
		if lead == 0xF0 {
			lower = 0x90
		} else if lead == 0xF4 {
			upper = 0x8F
		}
	default:
		return 1
	}
	n := 1
	for n <= need && n < len(data) {
		if data[n] < lower || data[n] > upper {
			break
		}
		lower, upper = 0x80, 0xBF
		n++
	}
	return n
}
