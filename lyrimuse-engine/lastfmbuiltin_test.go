package main

import (
	"encoding/base64"
	"os"
	"path/filepath"
	"testing"
)

// encodeLastfmAppBlob 跟 lyrimuse/scripts/lastfm-app-blob.py 的 encode 同一个算法,只给单测造文件。
func encodeLastfmAppBlob(key, secret string) string {
	plain := []byte("v1\n" + key + "\n" + secret)
	m := lastfmAppMask(len(plain))
	for i := range plain {
		plain[i] ^= m[i]
	}
	return base64.StdEncoding.EncodeToString(plain)
}

// 生成脚本 `lastfm-app-blob.py --encode` 对这对假凭据的输出;Core 的 LastfmBuiltinCredentials 单测解同一个向量。
const lastfmAppBlobVector = "nmefZecDvi3jVld8jZZFIGO+mkCRLz+V46T1hCMHtU65tZpOxaDWXxmr4vcjlyI9qD8HCZxw/IsXpAb7f0dnMqf7CFI="

func TestDecodeLastfmAppBlobMatchesScriptVector(t *testing.T) {
	c, err := decodeLastfmAppBlob([]byte(lastfmAppBlobVector + "\n"))
	if err != nil {
		t.Fatal(err)
	}
	if c.key != "0123456789abcdef0123456789abcdef" || c.secret != "fedcba9876543210fedcba9876543210" {
		t.Fatalf("decoded %+v", c)
	}
	if got := encodeLastfmAppBlob(c.key, c.secret); got != lastfmAppBlobVector {
		t.Fatalf("encode = %s, want the script's vector", got)
	}
}

// `lastfm-app-blob.py --encode` 带上账号那一行的输出;Core 单测解同一个向量。
const lastfmAppBlobAccountVector = "nmefZecDvi3jVld8jZZFIGO+mkCRLz+V46T1hCMHtU65tZpOxaDWXxmr4vcjlyI9qD8HCZxw/IsXpAb7f0dnMqf7CFL9ckEaP87gTDOs9pM="

func TestDecodeLastfmAppBlobAcceptsAccountLine(t *testing.T) {
	c, err := decodeLastfmAppBlob([]byte(lastfmAppBlobAccountVector))
	if err != nil {
		t.Fatal(err)
	}
	if c.key != "0123456789abcdef0123456789abcdef" || c.secret != "fedcba9876543210fedcba9876543210" {
		t.Fatalf("decoded %+v", c)
	}
}

func TestDecodeLastfmAppBlobRejectsMalformed(t *testing.T) {
	bad := map[string]string{
		"不是 base64": "%%%",
		"版本不认":      base64.StdEncoding.EncodeToString(xorMask([]byte("v2\nk\ns"))),
		"少一段":       base64.StdEncoding.EncodeToString(xorMask([]byte("v1\nk"))),
		"secret 为空": base64.StdEncoding.EncodeToString(xorMask([]byte("v1\nk\n"))),
		"账号行为空":     base64.StdEncoding.EncodeToString(xorMask([]byte("v1\nk\ns\n"))),
		"多一段":       base64.StdEncoding.EncodeToString(xorMask([]byte("v1\nk\ns\na\nb"))),
		"账号里有空格":    base64.StdEncoding.EncodeToString(xorMask([]byte("v1\nk\ns\na b"))),
		"key 里有空格":  encodeLastfmAppBlob("a b", "s"),
		"没混淆的明文也不认": base64.StdEncoding.EncodeToString([]byte("v1\nk\ns")),
	}
	for name, blob := range bad {
		if c, err := decodeLastfmAppBlob([]byte(blob)); err == nil {
			t.Errorf("%s: decoded %+v, want error", name, c)
		}
	}
}

func xorMask(b []byte) []byte {
	m := lastfmAppMask(len(b))
	out := make([]byte, len(b))
	for i := range b {
		out[i] = b[i] ^ m[i]
	}
	return out
}

func TestLastfmBuiltinReadsFileNextToEngine(t *testing.T) {
	dir := t.TempDir()
	savedPath := lastfmBuiltinPath
	restore := setLastfmBuiltinForTest("", "")
	t.Cleanup(func() { lastfmBuiltinPath = savedPath; restore() })

	lastfmBuiltinMu.Lock()
	lastfmBuiltinLoaded = false
	lastfmBuiltinMu.Unlock()
	lastfmBuiltinPath = func() string { return filepath.Join(dir, lastfmBuiltinFileName) }
	if _, ok := lastfmBuiltin(); ok {
		t.Fatal("no file: the build has no built-in key")
	}

	if err := os.WriteFile(filepath.Join(dir, lastfmBuiltinFileName), []byte(encodeLastfmAppBlob("bk", "bs")), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, ok := lastfmBuiltin(); ok {
		t.Fatal("the result is loaded once; a file appearing later is picked up only after a restart")
	}
	lastfmBuiltinMu.Lock()
	lastfmBuiltinLoaded = false
	lastfmBuiltinMu.Unlock()
	if c, ok := lastfmBuiltin(); !ok || c.key != "bk" || c.secret != "bs" {
		t.Fatalf("lastfmBuiltin = %+v, %v", c, ok)
	}
}
