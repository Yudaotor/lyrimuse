//go:build !darwin

// sandboxprobe 只在 darwin 上有内容。
package main

import (
	"fmt"
	"os"
)

func main() {
	fmt.Fprintln(os.Stderr, "sandboxprobe: only supported on darwin")
	os.Exit(2)
}
