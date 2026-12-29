package main

import (
	"os"
	"regexp"
	"strings"
	"testing"
)

// 包级正则用到时才编译,写错的模式启动时看不出来:这里全部编一遍。
func TestLazyRegexpsCompile(t *testing.T) {
	if len(lazyRegexps) < 200 {
		t.Fatalf("只登记了 %d 条", len(lazyRegexps))
	}
	for _, r := range lazyRegexps {
		if _, err := regexp.Compile(r.expr); err != nil {
			t.Errorf("%q:%v", r.expr, err)
		}
	}
}

// 包级变量不直接用 regexp.MustCompile:那样又回到启动时编译。
func TestPackageRegexpsAreLazy(t *testing.T) {
	decl := regexp.MustCompile(`(?m)^(?:var \w+ = |\t\w+ += |\t\t)regexp\.MustCompile\(`)
	files, err := os.ReadDir(".")
	if err != nil {
		t.Fatal(err)
	}
	for _, f := range files {
		if !strings.HasSuffix(f.Name(), ".go") || strings.HasSuffix(f.Name(), "_test.go") {
			continue
		}
		src, err := os.ReadFile(f.Name())
		if err != nil {
			t.Fatal(err)
		}
		if m := decl.FindString(string(src)); m != "" {
			t.Errorf("%s:%q 改用 lazyRE", f.Name(), strings.TrimSpace(m))
		}
	}
}
