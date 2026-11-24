package pluginhost

import (
	"encoding/xml"
	"errors"
	"io"
	"strings"

	"github.com/dop251/goja"
)

// ctx.xml.parse 的解析。交回的是给 prelude.js 包成只读对象用的原料:每个元素一个数组
// [标签名, 属性个数, 属性名, 属性值, …, 子节点 …],子节点是文本(字符串)或者另一个元素(数组)。
//
// 不认 DTD、不展开实体声明:DOCTYPE 整段跳过,实体只认 XML 预定义的五个和数字引用,别的引用一律是解析错误,
// 所以没有外部实体可读,也没有能层层展开的内部实体。输入的字节数、嵌套深度、节点数都有上限。见 09 章决策 411。

const (
	xmlTooLarge = "RangeError"
	xmlInvalid  = "SyntaxError"
)

// xmlAbortEvery:每解析这么多个记号问一次脚本是不是已经被打断。
const xmlAbortEvery = 1024

type xmlFailure struct {
	kind, message string
}

type xmlElement struct {
	name     string
	attrs    []string
	children []any
}

func xmlName(n xml.Name) string {
	if n.Space == "" {
		return n.Local
	}
	return n.Space + ":" + n.Local
}

// parseXML 把 text 解析成一棵元素树,返回根元素。nodes 数的是元素、属性和文本段。
func parseXML(text string, lim limits, aborted func() bool) (*xmlElement, *xmlFailure) {
	if len(text) > lim.maxXMLBytes {
		return nil, &xmlFailure{xmlTooLarge, "the document is larger than the limit"}
	}
	d := xml.NewDecoder(strings.NewReader(text))
	d.Strict = true
	// 交进来的已经是字符串,声明里写的 encoding 不再管。
	d.CharsetReader = func(_ string, input io.Reader) (io.Reader, error) { return input, nil }
	var root *xmlElement
	var stack []*xmlElement
	nodes := 0
	count := func(n int) *xmlFailure {
		if nodes += n; nodes > lim.maxXMLNodes {
			return &xmlFailure{xmlTooLarge, "the document has too many nodes"}
		}
		return nil
	}
	for tokens := 0; ; tokens++ {
		if tokens%xmlAbortEvery == 0 && aborted() {
			return nil, &xmlFailure{xmlInvalid, "interrupted"}
		}
		token, err := d.RawToken()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return nil, &xmlFailure{xmlInvalid, firstLine(err.Error())}
		}
		switch t := token.(type) {
		case xml.StartElement:
			if len(stack) == 0 && root != nil {
				return nil, &xmlFailure{xmlInvalid, "more than one root element"}
			}
			if len(stack) >= lim.maxXMLDepth {
				return nil, &xmlFailure{xmlTooLarge, "the document is nested too deeply"}
			}
			if failure := count(1 + len(t.Attr)); failure != nil {
				return nil, failure
			}
			e := &xmlElement{name: xmlName(t.Name), attrs: make([]string, 0, 2*len(t.Attr))}
			for _, a := range t.Attr {
				e.attrs = append(e.attrs, xmlName(a.Name), a.Value)
			}
			if len(stack) == 0 {
				root = e
			} else {
				parent := stack[len(stack)-1]
				parent.children = append(parent.children, e)
			}
			stack = append(stack, e)
		case xml.EndElement:
			if len(stack) == 0 || stack[len(stack)-1].name != xmlName(t.Name) {
				return nil, &xmlFailure{xmlInvalid, "unexpected end tag </" + xmlName(t.Name) + ">"}
			}
			stack = stack[:len(stack)-1]
		case xml.CharData:
			if len(stack) == 0 {
				if strings.TrimSpace(string(t)) != "" {
					return nil, &xmlFailure{xmlInvalid, "text outside the root element"}
				}
				continue
			}
			if len(t) == 0 {
				continue
			}
			parent := stack[len(stack)-1]
			if last := len(parent.children) - 1; last >= 0 {
				if before, isText := parent.children[last].(string); isText {
					parent.children[last] = before + string(t)
					continue
				}
			}
			if failure := count(1); failure != nil {
				return nil, failure
			}
			parent.children = append(parent.children, string(t))
		}
	}
	if len(stack) != 0 {
		return nil, &xmlFailure{xmlInvalid, "unexpected end of document inside <" + stack[len(stack)-1].name + ">"}
	}
	if root == nil {
		return nil, &xmlFailure{xmlInvalid, "the document has no root element"}
	}
	return root, nil
}

// xmlValue 把元素树变成脚本那一头的数组。树的深度不超过 maxXMLDepth,递归到不了危险的深度。
func xmlValue(vm *goja.Runtime, e *xmlElement) goja.Value {
	items := make([]any, 0, 2+len(e.attrs)+len(e.children))
	items = append(items, e.name, len(e.attrs)/2)
	for _, a := range e.attrs {
		items = append(items, a)
	}
	for _, child := range e.children {
		if element, ok := child.(*xmlElement); ok {
			items = append(items, xmlValue(vm, element))
		} else {
			items = append(items, child)
		}
	}
	return vm.NewArray(items...)
}

// installXMLNative 装 native.parseXML(text):成功交根元素的数组,失败交 {error: 错误的名字, message: 说明}。
func installXMLNative(vm *goja.Runtime, native *goja.Object, lim limits, aborted func() bool) {
	native.Set("parseXML", func(fc goja.FunctionCall) goja.Value {
		root, failure := parseXML(fc.Argument(0).String(), lim, aborted)
		if failure != nil {
			result := vm.NewObject()
			result.Set("error", failure.kind)
			result.Set("message", truncateUTF8(failure.message, maxErrorMessage))
			return result
		}
		return xmlValue(vm, root)
	})
}
