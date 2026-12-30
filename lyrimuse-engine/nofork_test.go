package main

import (
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// 引擎起子进程只走 internal/spawn(见 15 章决策 229):os/exec、os.StartProcess、syscall.ForkExec 都是 fork。
func TestEngineNeverForks(t *testing.T) {
	forks := regexp.MustCompile(`\b(exec\.(Command|CommandContext|Cmd)\b|os\.StartProcess\(|syscall\.(ForkExec|StartProcess|Exec)\()`)
	for _, pattern := range []string{"*.go", "internal/*/*.go"} {
		files, err := filepath.Glob(pattern)
		if err != nil || len(files) == 0 {
			t.Fatalf("%s: %v, %v", pattern, files, err)
		}
		for _, f := range files {
			if strings.HasSuffix(f, "_test.go") || strings.HasPrefix(f, "internal/testbin/") {
				continue
			}
			for i, line := range strings.Split(readSource(t, f), "\n") {
				code, _, _ := strings.Cut(line, "//")
				if m := forks.FindString(code); m != "" {
					t.Errorf("%s:%d 用了 %s,起子进程改用 internal/spawn", f, i+1, m)
				}
			}
		}
	}
}
