// Package tsdecl 给测试用:从一份 TypeScript 类型声明(.d.ts)的文本里取出导出的名字、接口的成员、类型别名的原文。
// 只有 _test.go 引用它。
//
// 认的是 docs/plugins/lyrimuse-plugin.d.ts 用到的那几种写法,不是 TypeScript 的完整语法:顶格写的
// `export interface X { … }` 和 `export type X = …;`,成员之间用分号隔开。
package tsdecl

import (
	"regexp"
	"slices"
	"strings"
)

// Member 是接口体里的一个成员。
type Member struct {
	// Name:成员名。索引签名和计算属性名是方括号连同里面的原文(`[Symbol.iterator]`、`[field: string]`)。
	Name string
	// Optional:名字后面带可选标记 `?`。
	Optional bool
	// Type:名字之后的原文,去掉可选标记和冒号:属性是它的类型,方法是参数表连同返回类型。
	Type string
}

var (
	exportRe  = regexp.MustCompile(`(?m)^export (?:interface|type) ([A-Za-z_$][\w$]*)`)
	identRe   = regexp.MustCompile(`^[A-Za-z_$][\w$]*`)
	literalRe = regexp.MustCompile(`"([^"\\]*)"`)
)

// stripComments 去掉 `//` 和 `/* */` 注释,字符串字面量里的内容原样留着。
func stripComments(src string) string {
	var b strings.Builder
	b.Grow(len(src))
	for i := 0; i < len(src); {
		switch c := src[i]; {
		case c == '/' && i+1 < len(src) && src[i+1] == '/':
			for i < len(src) && src[i] != '\n' {
				i++
			}
		case c == '/' && i+1 < len(src) && src[i+1] == '*':
			end := strings.Index(src[i+2:], "*/")
			if end < 0 {
				return b.String()
			}
			i += end + 4
		case c == '"' || c == '\'' || c == '`':
			j := i + 1
			for j < len(src) && src[j] != c {
				if src[j] == '\\' {
					j++
				}
				j++
			}
			j = min(j+1, len(src))
			b.WriteString(src[i:j])
			i = j
		default:
			b.WriteByte(c)
			i++
		}
	}
	return b.String()
}

// Exports 是这份声明导出的接口和类型别名的名字,按出现的先后。
func Exports(src string) []string {
	var names []string
	for _, m := range exportRe.FindAllStringSubmatch(stripComments(src), -1) {
		names = append(names, m[1])
	}
	return names
}

// declaration 找到 `export <kind> <name>` 这一条声明,返回名字之后的原文(已去注释)。
func declaration(src, kind, name string) (string, bool) {
	code := stripComments(src)
	re := regexp.MustCompile(`(?m)^export ` + kind + ` ` + regexp.QuoteMeta(name) + `\b`)
	loc := re.FindStringIndex(code)
	if loc == nil {
		return "", false
	}
	return code[loc[1]:], true
}

// splitTopLevel 把 text 在深度为 0 的 sep 处切开:花括号、圆括号、方括号里面的不切,字符串里面的不看。遇到多出来的
// 右括号就停(text 是从一个更大的块里截下来的时候,切到这个块收尾为止)。
func splitTopLevel(text string, sep byte) []string {
	var parts []string
	depth, start := 0, 0
	for i := 0; i < len(text); i++ {
		switch c := text[i]; {
		case c == '"' || c == '\'' || c == '`':
			for i++; i < len(text) && text[i] != c; i++ {
				if text[i] == '\\' {
					i++
				}
			}
		case c == '{' || c == '(' || c == '[':
			depth++
		case c == '}' || c == ')' || c == ']':
			if depth == 0 {
				return append(parts, text[start:i])
			}
			depth--
		case c == sep && depth == 0:
			parts = append(parts, text[start:i])
			start = i + 1
		}
	}
	return append(parts, text[start:])
}

// Interface 是 `export interface <name> { … }` 的成员,按出现的先后;同名的(重载)只留第一个。
func Interface(src, name string) ([]Member, bool) {
	after, ok := declaration(src, "interface", name)
	if !ok {
		return nil, false
	}
	open := strings.IndexByte(after, '{')
	if open < 0 {
		return nil, false
	}
	var members []Member
	seen := map[string]bool{}
	for _, statement := range splitTopLevel(after[open+1:], ';') {
		statement = strings.TrimPrefix(strings.TrimSpace(statement), "readonly ")
		if statement == "" {
			continue
		}
		var member Member
		if statement[0] == '[' {
			member.Name = "[" + splitTopLevel(statement[1:], ';')[0] + "]"
		} else {
			member.Name = identRe.FindString(statement)
		}
		if member.Name == "" {
			return nil, false
		}
		rest, optional := strings.CutPrefix(strings.TrimSpace(statement[len(member.Name):]), "?")
		member.Optional = optional
		member.Type = strings.TrimSpace(strings.TrimPrefix(rest, ":"))
		if !seen[member.Name] {
			seen[member.Name] = true
			members = append(members, member)
		}
	}
	return members, true
}

// FieldNames 是 Interface 里有名字的成员(不算索引签名和计算属性名),排好序。
func FieldNames(src, name string) ([]string, bool) {
	members, ok := Interface(src, name)
	names := make([]string, 0, len(members))
	for _, m := range members {
		if !strings.HasPrefix(m.Name, "[") {
			names = append(names, m.Name)
		}
	}
	slices.Sort(names)
	return names, ok
}

// Alias 是 `export type <name> = …;` 等号之后的原文。
func Alias(src, name string) (string, bool) {
	after, ok := declaration(src, "type", name)
	if !ok {
		return "", false
	}
	eq := strings.IndexByte(after, '=')
	if eq < 0 {
		return "", false
	}
	return strings.TrimSpace(splitTopLevel(after[eq+1:], ';')[0]), true
}

// StringLiterals 是一段类型原文里的字符串字面量,按出现的先后。
func StringLiterals(typeText string) []string {
	var out []string
	for _, m := range literalRe.FindAllStringSubmatch(typeText, -1) {
		out = append(out, m[1])
	}
	return out
}
