//go:build !darwin

// Package seatbelt 只在 darwin 上有实现;别的平台上 Apply 一律失败,调用方据此拒绝运行。
package seatbelt

import "errors"

var errUnsupported = errors.New("seatbelt sandbox is only available on darwin")

// Apply 在非 darwin 平台上总是失败。
func Apply() error { return errUnsupported }

// Check 在非 darwin 平台上总是 false。
func Check(pid int) bool { return false }

// Footprint 在非 darwin 平台上总是失败。
func Footprint(pid int) (uint64, error) { return 0, errUnsupported }
