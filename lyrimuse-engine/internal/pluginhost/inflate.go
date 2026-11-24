package pluginhost

import (
	"bytes"
	"compress/flate"
	"compress/gzip"
	"compress/zlib"
	"io"

	"github.com/dop251/goja"
)

// ctx.zlib.inflate 的解压。输出有上限(防压缩炸弹):解出来的字节数一超过 max 就停,不把整份解完。见 09 章决策 411。

// inflateChunk:一次从解压器里读多少字节。每读一块问一次脚本是不是已经被打断。
const inflateChunk = 64 << 10

const (
	inflateTooLarge = "RangeError"
	inflateCorrupt  = "DataError"
)

// inflate 解压 src。format 是 "zlib"、"deflate-raw"、"gzip" 之一;输出超过 max 字节返回 inflateTooLarge,
// 数据坏了(含截断)返回 inflateCorrupt。
func inflate(format string, src []byte, max int, aborted func() bool) ([]byte, string) {
	var r io.Reader
	var err error
	switch format {
	case "zlib":
		r, err = zlib.NewReader(bytes.NewReader(src))
	case "gzip":
		r, err = gzip.NewReader(bytes.NewReader(src))
	case "deflate-raw":
		r = flate.NewReader(bytes.NewReader(src))
	default:
		return nil, errNotSupported
	}
	if err != nil {
		return nil, inflateCorrupt
	}
	out := []byte{}
	buf := make([]byte, inflateChunk)
	for {
		if aborted() {
			return nil, inflateCorrupt
		}
		n, err := r.Read(buf)
		if len(out)+n > max {
			return nil, inflateTooLarge
		}
		out = append(out, buf[:n]...)
		if err == io.EOF {
			return out, ""
		}
		if err != nil {
			return nil, inflateCorrupt
		}
	}
}

// installInflateNative 装 native.inflate(format, bytes, maxBytes):成功交 ArrayBuffer,失败交错误的名字。
// maxBytes 是 prelude.js 定好的那个数:脚本给的值和宿主的上限 maxInflateBytes 里小的那个。
func installInflateNative(vm *goja.Runtime, native *goja.Object, lim limits, aborted func() bool) {
	native.Set("maxInflateBytes", lim.maxInflateBytes)
	native.Set("inflate", func(fc goja.FunctionCall) goja.Value {
		src, _ := fc.Argument(1).Export().([]byte)
		out, failure := inflate(fc.Argument(0).String(), src, int(fc.Argument(2).ToInteger()), aborted)
		if failure != "" {
			return vm.ToValue(failure)
		}
		return vm.ToValue(vm.NewArrayBuffer(out))
	})
}
