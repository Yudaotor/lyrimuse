package pluginhost

import (
	"strings"
	"unicode/utf16"
	"unicode/utf8"

	"golang.org/x/text/encoding"
	"golang.org/x/text/encoding/simplifiedchinese"
	"golang.org/x/text/encoding/traditionalchinese"
	"golang.org/x/text/transform"
)

// TextDecoder 在 UTF-8 之外认的三种编码。名字是 prelude.js 从标签归出来的那一个。
const (
	encodingUTF16LE = "utf-16le"
	encodingGBK     = "gbk"
	encodingBig5    = "big5"
)

// textDecodeChunk:多字节编码一次转多少字节。每转完一块问一次脚本是不是已经被打断。
const textDecodeChunk = 64 << 10

// decodeText 把 data 按 name 这种编码解成字符串。fatal 为真时碰到解不了的字节返回 ok=false,否则换成 U+FFFD。
// aborted 隔一段调一次,返回真就提前收手(这时交回的字符串不完整,调用方不该再用)。
func decodeText(name string, data []byte, fatal, ignoreBOM bool, aborted func() bool) (text string, ok bool) {
	switch name {
	case encodingUTF16LE:
		return decodeUTF16LE(data, fatal, ignoreBOM, aborted)
	case encodingGBK:
		// WHATWG 的 gbk 解码器就是 gb18030 的解码器。
		return decodeMultiByte(simplifiedchinese.GB18030.NewDecoder(), data, fatal, aborted)
	case encodingBig5:
		return decodeMultiByte(traditionalchinese.Big5.NewDecoder(), data, fatal, aborted)
	}
	return "", false
}

func decodeUTF16LE(data []byte, fatal, ignoreBOM bool, aborted func() bool) (string, bool) {
	if !ignoreBOM && len(data) >= 2 && data[0] == 0xFF && data[1] == 0xFE {
		data = data[2:]
	}
	var out strings.Builder
	out.Grow(len(data) / 2)
	unit := func(i int) rune { return rune(data[i]) | rune(data[i+1])<<8 }
	for i := 0; i < len(data); i += 2 {
		if i&(textDecodeChunk-1) == 0 && aborted() {
			return "", false
		}
		r := rune(utf8.RuneError)
		switch {
		case i+1 >= len(data):
			// 落单的最后一个字节。
		case !utf16.IsSurrogate(unit(i)):
			r = unit(i)
		case i+3 < len(data):
			if pair := utf16.DecodeRune(unit(i), unit(i+2)); pair != utf8.RuneError {
				r = pair
				i += 2
			}
		}
		if r == utf8.RuneError && fatal && (i+1 >= len(data) || unit(i) != utf8.RuneError) {
			return "", false
		}
		out.WriteRune(r)
	}
	return out.String(), true
}

// decodeMultiByte 用 x/text 的解码器转。它碰到解不了的字节直接写 U+FFFD、不报错,所以 fatal 模式看的是输出里
// 有没有 U+FFFD:输入里合法地编着 U+FFFD(gb18030 的 84 31 A4 37)时也按解不了算。
func decodeMultiByte(decoder *encoding.Decoder, data []byte, fatal bool, aborted func() bool) (string, bool) {
	var out strings.Builder
	out.Grow(len(data))
	buf := make([]byte, textDecodeChunk)
	for len(data) > 0 {
		if aborted() {
			return "", false
		}
		nDst, nSrc, err := decoder.Transform(buf, data, true)
		if err != nil && err != transform.ErrShortDst {
			return "", false
		}
		if nDst == 0 && nSrc == 0 {
			return "", false
		}
		out.Write(buf[:nDst])
		data = data[nSrc:]
	}
	text := out.String()
	if fatal && strings.ContainsRune(text, utf8.RuneError) {
		return "", false
	}
	return text, true
}
