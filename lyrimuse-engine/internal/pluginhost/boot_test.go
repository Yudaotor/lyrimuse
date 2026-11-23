package pluginhost

import (
	"bytes"
	"errors"
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"strings"
	"testing"
	"time"

	"github.com/dlclark/regexp2/v2"
)

// 不并行:它临时改进程级的设置,并行的测试要等所有不并行的测试跑完才继续。
func TestApplyProcessLimitsSetsEveryProcessWideLimit(t *testing.T) {
	l := productionLimits
	l.regexMatchTimeout = 1234 * time.Millisecond
	l.memoryLimitBytes = 777 << 20
	l.maxGoStackBytes = 96 << 20
	l.maxProcs = runtime.GOMAXPROCS(0) + 1
	oldRegex, oldMemory, oldProcs := regexp2.DefaultMatchTimeout, debug.SetMemoryLimit(-1), runtime.GOMAXPROCS(0)
	oldStack := debug.SetMaxStack(1 << 30)
	applyProcessLimits(l)
	gotRegex, gotMemory, gotProcs := regexp2.DefaultMatchTimeout, debug.SetMemoryLimit(-1), runtime.GOMAXPROCS(0)
	gotStack := debug.SetMaxStack(oldStack)
	regexp2.DefaultMatchTimeout = oldRegex
	debug.SetMemoryLimit(oldMemory)
	runtime.GOMAXPROCS(oldProcs)
	if gotRegex != l.regexMatchTimeout || gotMemory != l.memoryLimitBytes || gotProcs != l.maxProcs || gotStack != l.maxGoStackBytes {
		t.Fatalf("regex timeout %v, memory limit %d, GOMAXPROCS %d, max stack %d; want %+v", gotRegex, gotMemory, gotProcs, gotStack, l)
	}
}

type untouchable struct{ t *testing.T }

func (u untouchable) Read([]byte) (int, error) {
	u.t.Error("boot read stdin before the sandbox was confirmed")
	return 0, errors.New("stdin must not be read")
}

func refusingEnv(t *testing.T, apply func() error, leaks func() bool) (bootEnv, *bytes.Buffer, *bytes.Buffer) {
	var stdout, stderr bytes.Buffer
	return bootEnv{
		applySandbox: apply,
		sandboxLeaks: leaks,
		getenv: func(name string) string {
			t.Errorf("boot read the environment variable %s before the sandbox was confirmed", name)
			return ""
		},
		stdin:  untouchable{t},
		stdout: &stdout,
		stderr: &stderr,
		exit:   func(int) { t.Error("boot must return its exit code, not call exit") },
	}, &stdout, &stderr
}

func TestBootRefusesToRunWhenTheSandboxCannotBeApplied(t *testing.T) {
	t.Parallel()
	leakChecked := false
	env, stdout, stderr := refusingEnv(t, func() error { return errors.New("sandbox_init returned -1") }, func() bool {
		leakChecked = true
		return false
	})
	if code := boot(env); code != exitSandboxNotApplied {
		t.Fatalf("exit code %d, want %d", code, exitSandboxNotApplied)
	}
	if leakChecked || stdout.Len() != 0 || !strings.Contains(stderr.String(), "sandbox_init returned -1") {
		t.Fatalf("leakChecked=%v stdout=%q stderr=%q", leakChecked, stdout.String(), stderr.String())
	}
}

func TestBootRefusesToRunWhenTheSandboxDoesNotHold(t *testing.T) {
	t.Parallel()
	env, stdout, stderr := refusingEnv(t, func() error { return nil }, func() bool { return true })
	if code := boot(env); code != exitSandboxLeaks {
		t.Fatalf("exit code %d, want %d", code, exitSandboxLeaks)
	}
	if stdout.Len() != 0 || !strings.Contains(stderr.String(), "not in effect") {
		t.Fatalf("stdout=%q stderr=%q", stdout.String(), stderr.String())
	}
}

func TestSelfCheckProbeSeesAnOpenableFileOutsideTheSandbox(t *testing.T) {
	t.Parallel()
	// 测试进程没套沙箱:自检用的那个探针在这里必须报「打得开」,否则它在沙箱里报「打不开」就说明不了什么。
	if !canOpenPasswd() {
		t.Fatal("canOpenPasswd is false in an unsandboxed process")
	}
}

// productionFiles 解析 plugin-host 进产物的全部 Go 源文件(不含测试)。
func productionFiles(t *testing.T) (*token.FileSet, map[string]*ast.File) {
	t.Helper()
	fset := token.NewFileSet()
	files := map[string]*ast.File{}
	for _, dir := range []string{".", "../seatbelt", "../../cmd/plugin-host"} {
		entries, err := os.ReadDir(dir)
		if err != nil {
			t.Fatal(err)
		}
		for _, e := range entries {
			if e.IsDir() || !strings.HasSuffix(e.Name(), ".go") || strings.HasSuffix(e.Name(), "_test.go") {
				continue
			}
			path := filepath.Join(dir, e.Name())
			f, err := parser.ParseFile(fset, path, nil, parser.ParseComments)
			if err != nil {
				t.Fatal(err)
			}
			files[filepath.ToSlash(path)] = f
		}
	}
	return fset, files
}

func selectorName(n ast.Node) string {
	sel, ok := n.(*ast.SelectorExpr)
	if !ok {
		return ""
	}
	if x, ok := sel.X.(*ast.Ident); ok {
		return x.Name + "." + sel.Sel.Name
	}
	return ""
}

// plugin-host 没有不套沙箱的入口:不看命令行、不看构建标签,环境变量只在沙箱确认之后读握手上限那一个,
// 套沙箱的函数只在 Main 里接了一次线。
func TestThereIsNoWayToRunWithoutTheSandbox(t *testing.T) {
	t.Parallel()
	_, files := productionFiles(t)
	uses := map[string][]string{}
	for path, f := range files {
		for _, group := range f.Comments {
			for _, c := range group.List {
				if strings.HasPrefix(c.Text, "//go:build") || strings.HasPrefix(c.Text, "// +build") {
					if !strings.HasPrefix(path, "../seatbelt/") {
						t.Errorf("%s has a build constraint (%s): a tag must not be able to swap plugin-host's code", path, c.Text)
					} else if c.Text != "//go:build darwin" && c.Text != "//go:build !darwin" {
						t.Errorf("%s: the seatbelt binding may only be constrained by darwin, got %q", path, c.Text)
					}
				}
			}
		}
		for _, imp := range f.Imports {
			switch imp.Path.Value {
			case `"flag"`, `"C"`, `"os/exec"`, `"net"`, `"net/http"`:
				t.Errorf("%s imports %s", path, imp.Path.Value)
			}
		}
		ast.Inspect(f, func(n ast.Node) bool {
			if fn, ok := n.(*ast.FuncDecl); ok && fn.Name.Name == "init" && fn.Recv == nil {
				t.Errorf("%s has an init function: nothing may run before boot", path)
			}
			if name := selectorName(n); name != "" {
				uses[name] = append(uses[name], path)
			}
			return true
		})
	}
	for _, forbidden := range []string{"os.Args", "os.LookupEnv", "os.Environ", "syscall.Getenv", "os.OpenFile", "os.ReadFile", "os.Create"} {
		if where := uses[forbidden]; len(where) > 0 {
			t.Errorf("%s is used in %v", forbidden, where)
		}
	}
	for name, wantOnce := range map[string]string{
		"os.Getenv":          "main.go",
		"os.Open":            "main.go",
		"os.Stdin":           "main.go",
		"seatbelt.Apply":     "main.go",
		"env.applySandbox":   "main.go",
		"env.sandboxLeaks":   "main.go",
		"env.getenv":         "main.go",
		"env.stdin":          "main.go",
		"pluginhost.Main":    "../../cmd/plugin-host/main.go",
		"seatbelt.Check":     "",
		"seatbelt.Footprint": "",
	} {
		where := uses[name]
		if wantOnce == "" {
			if len(where) != 0 {
				t.Errorf("%s is used in %v", name, where)
			}
			continue
		}
		if len(where) != 1 || where[0] != wantOnce {
			t.Errorf("%s: used in %v, want exactly once in %s", name, where, wantOnce)
		}
	}
}

func TestBootOrderIsSandboxBeforeEverythingElse(t *testing.T) {
	t.Parallel()
	fset, files := productionFiles(t)
	var bootFn, mainFn, entry *ast.FuncDecl
	for path, f := range files {
		for _, decl := range f.Decls {
			fn, ok := decl.(*ast.FuncDecl)
			if !ok {
				continue
			}
			switch {
			case path == "main.go" && fn.Name.Name == "boot":
				bootFn = fn
			case path == "main.go" && fn.Name.Name == "Main":
				mainFn = fn
			case path == "../../cmd/plugin-host/main.go" && fn.Name.Name == "main":
				entry = fn
			}
		}
	}
	if bootFn == nil || mainFn == nil || entry == nil {
		t.Fatal("boot, Main or main not found")
	}
	if len(entry.Body.List) != 1 || len(mainFn.Body.List) != 1 {
		t.Fatalf("main has %d statements and Main has %d: each must be a single call", len(entry.Body.List), len(mainFn.Body.List))
	}
	// Main 接的是真的那一份:套沙箱的是 seatbelt.Apply,自检是打开 /etc/passwd,别的都是进程自己的东西。
	wiring := map[string]string{}
	ast.Inspect(mainFn.Body, func(n ast.Node) bool {
		if kv, ok := n.(*ast.KeyValueExpr); ok {
			key, _ := kv.Key.(*ast.Ident)
			value := selectorName(kv.Value)
			if id, ok := kv.Value.(*ast.Ident); ok {
				value = id.Name
			}
			if key != nil {
				wiring[key.Name] = value
			}
		}
		return true
	})
	wantWiring := map[string]string{
		"applySandbox": "seatbelt.Apply", "sandboxLeaks": "canOpenPasswd", "getenv": "os.Getenv",
		"stdin": "os.Stdin", "stdout": "os.Stdout", "stderr": "os.Stderr", "exit": "os.Exit",
	}
	if len(wiring) != len(wantWiring) {
		t.Errorf("Main wires %v", wiring)
	}
	for field, want := range wantWiring {
		if wiring[field] != want {
			t.Errorf("Main wires %s to %q, want %s", field, wiring[field], want)
		}
	}
	// boot 里这几步在源码里出现的先后就是执行的先后(函数体是一条直线,两个失败分支各自 return)。
	order := []string{"time.Now", "env.applySandbox", "env.sandboxLeaks", "applyProcessLimits", "newServer"}
	firstAt := map[string]token.Pos{}
	ast.Inspect(bootFn.Body, func(n ast.Node) bool {
		name := selectorName(n)
		if id, ok := n.(*ast.Ident); ok && (id.Name == "applyProcessLimits" || id.Name == "newServer") {
			name = id.Name
		}
		if name == "" {
			return true
		}
		if _, seen := firstAt[name]; !seen {
			firstAt[name] = n.Pos()
		}
		return true
	})
	for i, step := range order {
		pos, ok := firstAt[step]
		if !ok {
			t.Fatalf("boot does not call %s", step)
		}
		if i > 0 && pos < firstAt[order[i-1]] {
			t.Errorf("boot calls %s (%s) before %s", step, fset.Position(pos), order[i-1])
		}
	}
	lastSandboxStep := firstAt["env.sandboxLeaks"]
	for _, late := range []string{"env.getenv", "env.stdin", "env.stdout", "env.exit"} {
		if pos, ok := firstAt[late]; !ok || pos < lastSandboxStep {
			t.Errorf("boot touches %s before the sandbox self-check (or not at all)", late)
		}
	}
	// 两个失败分支都在碰 stdin 之前 return。
	returns := 0
	for _, stmt := range bootFn.Body.List {
		if ifStmt, ok := stmt.(*ast.IfStmt); ok && ifStmt.End() < firstAt["newServer"] {
			if _, ok := ifStmt.Body.List[len(ifStmt.Body.List)-1].(*ast.ReturnStmt); ok {
				returns++
			}
		}
	}
	if returns != 2 {
		t.Errorf("boot has %d early returns before newServer, want 2", returns)
	}
}
