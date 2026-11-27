package tsdecl

import (
	"slices"
	"testing"
)

const sample = `// header with "quotes" and a { brace
/** A union. */
export type Kind =
  | "a"
  | "b; c";

/** An interface with a { brace and a "quote" in its comment. */
export interface Thing<Body> extends Error {
  /** A property. */
  id: string;
  readonly kind?: Kind | "extra";
  // overloads keep one entry
  fetch(url: string, init: { mode: "x"; n?: number }): Promise<Body>;
  fetch(url: string): Promise<string>;
  options?: { ttlSecs?: number };
  [Symbol.iterator](): Iterator<string>;
  [field: string]: unknown;
}

export type Handler = (thing: Thing<string>) => void;
interface NotExported { hidden: string; }
`

func TestExportsInterfaceAndAlias(t *testing.T) {
	if got := Exports(sample); !slices.Equal(got, []string{"Kind", "Thing", "Handler"}) {
		t.Fatalf("Exports: %v", got)
	}
	names, ok := FieldNames(sample, "Thing")
	if want := []string{"fetch", "id", "kind", "options"}; !ok || !slices.Equal(names, want) {
		t.Fatalf("FieldNames: %v %v", names, ok)
	}
	members, _ := Interface(sample, "Thing")
	var all []string
	for _, m := range members {
		all = append(all, m.Name)
	}
	if want := []string{"id", "kind", "fetch", "options", "[Symbol.iterator]", "[field: string]"}; !slices.Equal(all, want) {
		t.Fatalf("Interface: %v", all)
	}
	if members[0].Optional || !members[1].Optional || members[2].Optional || !members[3].Optional {
		t.Fatalf("optional marks: %+v", members)
	}
	if members[1].Type != `Kind | "extra"` || members[3].Type != "{ ttlSecs?: number }" ||
		members[2].Type != `(url: string, init: { mode: "x"; n?: number }): Promise<Body>` {
		t.Fatalf("member types: %+v", members)
	}
	alias, ok := Alias(sample, "Kind")
	if got := StringLiterals(alias); !ok || !slices.Equal(got, []string{"a", "b; c"}) {
		t.Fatalf("Alias Kind: %q %v", alias, got)
	}
	if alias, ok := Alias(sample, "Handler"); !ok || alias != "(thing: Thing<string>) => void" {
		t.Fatalf("Alias Handler: %q", alias)
	}
	for _, missing := range []string{"NotExported", "Thin", "Kind"} {
		if _, ok := Interface(sample, missing); ok {
			t.Errorf("Interface(%q) should not be found", missing)
		}
	}
	if _, ok := Alias(sample, "Thing"); ok {
		t.Error("Alias(Thing) should not be found")
	}
}
