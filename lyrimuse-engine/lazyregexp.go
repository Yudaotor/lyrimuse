package main

import (
	"regexp"
	"sync"
)

// 包级正则第一次用到时才编译。两百多条里大多数只在某个歌词源、某个播放器、某种语言下用得到,一起在启动时编译要占
// 约 3MB 常驻。见 15 章决策 219。
//
// 只给包级变量用:每条都进 lazyRegexps,TestLazyRegexpsCompile 把它们全部编一遍,写错的模式在单测里就红。

type lazyRegexp struct {
	expr    string
	compile func() *regexp.Regexp
}

// lazyRegexps 全部包级正则,单测核对用。包初始化之后不再变。
var lazyRegexps []*lazyRegexp

func lazyRE(expr string) *lazyRegexp {
	r := &lazyRegexp{expr: expr, compile: sync.OnceValue(func() *regexp.Regexp { return regexp.MustCompile(expr) })}
	lazyRegexps = append(lazyRegexps, r)
	return r
}

func (r *lazyRegexp) String() string { return r.expr }

func (r *lazyRegexp) MatchString(s string) bool            { return r.compile().MatchString(s) }
func (r *lazyRegexp) Match(b []byte) bool                  { return r.compile().Match(b) }
func (r *lazyRegexp) FindString(s string) string           { return r.compile().FindString(s) }
func (r *lazyRegexp) FindStringIndex(s string) []int       { return r.compile().FindStringIndex(s) }
func (r *lazyRegexp) FindStringSubmatch(s string) []string { return r.compile().FindStringSubmatch(s) }
func (r *lazyRegexp) FindStringSubmatchIndex(s string) []int {
	return r.compile().FindStringSubmatchIndex(s)
}
func (r *lazyRegexp) FindSubmatch(b []byte) [][]byte         { return r.compile().FindSubmatch(b) }
func (r *lazyRegexp) FindSubmatchIndex(b []byte) []int       { return r.compile().FindSubmatchIndex(b) }
func (r *lazyRegexp) FindAllString(s string, n int) []string { return r.compile().FindAllString(s, n) }
func (r *lazyRegexp) FindAllStringIndex(s string, n int) [][]int {
	return r.compile().FindAllStringIndex(s, n)
}
func (r *lazyRegexp) FindAllStringSubmatch(s string, n int) [][]string {
	return r.compile().FindAllStringSubmatch(s, n)
}
func (r *lazyRegexp) FindAllStringSubmatchIndex(s string, n int) [][]int {
	return r.compile().FindAllStringSubmatchIndex(s, n)
}
func (r *lazyRegexp) ReplaceAllString(s, repl string) string {
	return r.compile().ReplaceAllString(s, repl)
}
func (r *lazyRegexp) ReplaceAllStringFunc(s string, f func(string) string) string {
	return r.compile().ReplaceAllStringFunc(s, f)
}
func (r *lazyRegexp) Split(s string, n int) []string { return r.compile().Split(s, n) }
