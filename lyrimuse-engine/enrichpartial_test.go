package main

import (
	"go/ast"
	"go/parser"
	"go/token"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestEnrichMapLeanLeavesOutVerdicts(t *testing.T) {
	full := filledEntry(t)
	c := enrichMapOf(map[string]enrichEntry{"k": full})
	want := full
	want.LyricsDecision, want.LyricsDecisionApplied, want.partial = nil, nil, true
	n := 0
	for k, got := range c.lean() {
		n++
		if k != "k" || !reflect.DeepEqual(got, want) {
			t.Errorf("除了两槽判决,别的都要跟完整的一样:\n%+v\n%+v", got, want)
		}
		func() {
			defer func() {
				if recover() == nil {
					t.Error("不完整的条目写回主缓存必须被挡住")
				}
			}()
			c.set("k", got)
		}()
	}
	if n != 1 || !reflect.DeepEqual(c.at("k"), full) {
		t.Errorf("该走到 1 条、原来那条不动,走到 %d 条", n)
	}
}

// briefSkips:这种类型的字段 brief() 不取(清单、表、判决)。
func briefSkips(t reflect.Type) bool {
	return t.Kind() == reflect.Slice || t.Kind() == reflect.Map || t == reflect.TypeFor[*lyricsDecision]()
}

// partialWalkProblems 找 brief() / lean() 遍历里的两种错:碰了没取出来的字段,把不完整的条目写回去。循环体里
// 「e = ….at(…)」之后的不算。
func partialWalkProblems(fset *token.FileSet, file *ast.File) (walks int, problems []string) {
	skipped := map[string]map[string]bool{"brief": {}, "lean": {}}
	et := reflect.TypeFor[enrichEntry]()
	for i := range et.NumField() {
		f := et.Field(i)
		skipped["lean"][f.Name] = f.Type == reflect.TypeFor[*lyricsDecision]()
		skipped["brief"][f.Name] = briefSkips(f.Type)
	}
	ast.Inspect(file, func(n ast.Node) bool {
		r, ok := n.(*ast.RangeStmt)
		if !ok {
			return true
		}
		call, ok := r.X.(*ast.CallExpr)
		if !ok {
			return true
		}
		sel, ok := call.Fun.(*ast.SelectorExpr)
		if !ok || skipped[sel.Sel.Name] == nil || len(call.Args) != 0 {
			return true
		}
		walks++
		value, ok := r.Value.(*ast.Ident)
		if !ok {
			return true
		}
		whole := token.Pos(-1)
		ast.Inspect(r.Body, func(n ast.Node) bool {
			as, ok := n.(*ast.AssignStmt)
			if !ok || len(as.Lhs) == 0 || len(as.Rhs) != 1 {
				return true
			}
			id, ok := as.Lhs[0].(*ast.Ident)
			from, isCall := as.Rhs[0].(*ast.CallExpr)
			if !ok || !isCall || id.Name != value.Name {
				return true
			}
			if s, ok := from.Fun.(*ast.SelectorExpr); ok && s.Sel.Name == "at" && (whole < 0 || as.End() < whole) {
				whole = as.End()
			}
			return true
		})
		ast.Inspect(r.Body, func(n ast.Node) bool {
			if n == nil || whole >= 0 && n.Pos() >= whole {
				return n != nil
			}
			switch x := n.(type) {
			case *ast.SelectorExpr:
				if id, ok := x.X.(*ast.Ident); ok && id.Name == value.Name && skipped[sel.Sel.Name][x.Sel.Name] {
					problems = append(problems, fset.Position(x.Pos()).String()+": "+sel.Sel.Name+"() 没取 "+x.Sel.Name)
				}
			case *ast.CallExpr:
				if s, ok := x.Fun.(*ast.SelectorExpr); ok && s.Sel.Name == "set" && len(x.Args) == 2 {
					if id, ok := x.Args[1].(*ast.Ident); ok && id.Name == value.Name {
						problems = append(problems, fset.Position(x.Pos()).String()+": 写回了不完整的条目")
					}
				}
			}
			return true
		})
		return true
	})
	return walks, problems
}

func TestPartialWalksStayPartial(t *testing.T) {
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	walks := 0
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") {
			continue
		}
		src := readSource(t, f)
		if !strings.Contains(src, ".brief()") && !strings.Contains(src, ".lean()") {
			continue
		}
		fset := token.NewFileSet()
		file, err := parser.ParseFile(fset, f, src, parser.SkipObjectResolution)
		if err != nil {
			t.Fatal(err)
		}
		n, problems := partialWalkProblems(fset, file)
		walks += n
		for _, p := range problems {
			t.Error(p)
		}
	}
	if walks < 30 {
		t.Errorf("只认出 %d 处遍历,这条守卫多半没在看", walks)
	}

	bad := "package main\nfunc f(m enrichMap) {\n" +
		"for k, e := range m.brief() { _ = e.Players; m.set(k, e) }\n" +
		"for k, e := range m.lean() { _ = e.Players; _ = e.LyricsDecision; e = m.at(k); _ = e.LyricsDecision; m.set(k, e) }\n}\n"
	fset := token.NewFileSet()
	file, err := parser.ParseFile(fset, "bad.go", bad, 0)
	if err != nil {
		t.Fatal(err)
	}
	if n, problems := partialWalkProblems(fset, file); n != 2 || len(problems) != 3 {
		t.Errorf("该认出 2 处遍历、3 个错,得到 %d 处、%v", n, problems)
	}
}
