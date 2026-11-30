package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
)

// `lyrimuse-engine plugin-sign`:给歌词源插件的作者用的签名工具。
//
//   - `plugin-sign --new-key <密钥文件>`:生成一把 Ed25519 私钥,写成 PKCS#8 的 PEM(跟 `openssl genpkey -algorithm ed25519`
//     写出来的是同一种文件),权限 0600,已有同名文件时不覆盖;输出里是要写进清单 publicKey 的公钥。
//   - `plugin-sign --key <密钥文件> [--out <文件>] <脚本>`:清单的 publicKey 必须就是这把私钥的公钥;去掉脚本末尾已有的
//     签名行,签名,把带新签名行的全文写回原文件(给了 --out 就写到那里)。
//
// stdout 是一份 JSON(pluginSignReport)。退出码见 pluginToolExit*。签名的格式见 pluginsignature.go。

// pluginToolStageSignature:输出里一条错误出在签名这一步。
const pluginToolStageSignature = "signature"

// 签名这一步的错误代码。
const (
	pluginSignatureCodeMissing     = "signature_missing"   // 清单有 publicKey,文件末尾没有签名行
	pluginSignatureCodeInvalid     = "signature_invalid"   // 签名行写坏了,或者跟文件、公钥对不上
	pluginSignatureCodeUnused      = "signature_unused"    // 有签名行、清单没有 publicKey(警告)
	pluginSignatureCodeKeyFile     = "key_file"            // 密钥文件读不了、写不了,或者不是 Ed25519 私钥
	pluginSignatureCodeKeyMismatch = "public_key_mismatch" // 清单的 publicKey 缺了,或者不是这把私钥的公钥
)

// pluginSignReport 是 plugin-sign 的输出。
type pluginSignReport struct {
	OK bool `json:"ok"`
	// PublicKey:这把密钥的公钥,清单 publicKey 要写的值;Fingerprint:它的 sha256(十六进制)。
	PublicKey   string `json:"publicKey,omitempty"`
	Fingerprint string `json:"fingerprint,omitempty"`
	// File:写出的文件(新密钥,或者签好的脚本);SHA256 / Bytes:签好的脚本全文的 sha256 和字节数。
	File   string            `json:"file,omitempty"`
	SHA256 string            `json:"sha256,omitempty"`
	Bytes  int               `json:"bytes,omitempty"`
	Errors []pluginToolIssue `json:"errors"`
}

func (r *pluginSignReport) fail(code string, tool bool, detail string) (pluginSignReport, int) {
	r.Errors = append(r.Errors, pluginToolIssue{Stage: pluginToolStageSignature, Code: code, Detail: detail, tool: tool})
	return *r, pluginToolExit(r.Errors)
}

func (r *pluginSignReport) setKey(key ed25519.PrivateKey) {
	public := key.Public().(ed25519.PublicKey)
	r.PublicKey, r.Fingerprint = base64.StdEncoding.EncodeToString(public), pluginKeyFingerprint(public)
}

// pluginNewSigningKey 生成一把私钥写进 path。
func pluginNewSigningKey(path string) (pluginSignReport, int) {
	report := pluginSignReport{Errors: []pluginToolIssue{}}
	_, key, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return report.fail(pluginSignatureCodeKeyFile, true, err.Error())
	}
	der, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return report.fail(pluginSignatureCodeKeyFile, true, err.Error())
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return report.fail(pluginSignatureCodeKeyFile, true, err.Error())
	}
	_, err = f.Write(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}))
	if err = errors.Join(err, f.Close()); err != nil {
		return report.fail(pluginSignatureCodeKeyFile, true, err.Error())
	}
	report.setKey(key)
	report.OK, report.File = true, path
	return report, pluginToolExitOK
}

// pluginReadSigningKey 读 PKCS#8 PEM 里的 Ed25519 私钥。
func pluginReadSigningKey(path string) (ed25519.PrivateKey, error) {
	raw, err := readPluginFile(path, pluginMetaMaxBytes)
	if err != nil {
		return nil, err
	}
	block, _ := pem.Decode(raw)
	if block == nil || block.Type != "PRIVATE KEY" {
		return nil, errors.New("not a PEM file with a PRIVATE KEY block")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, err
	}
	key, ok := parsed.(ed25519.PrivateKey)
	if !ok {
		return nil, errors.New("not an Ed25519 private key")
	}
	return key, nil
}

// pluginSign 给 script 这个文件签名,结果写到 out(空串 = 写回 script)。
func pluginSign(keyPath, script, out string) (pluginSignReport, int) {
	report := pluginSignReport{Errors: []pluginToolIssue{}}
	key, err := pluginReadSigningKey(keyPath)
	if err != nil {
		return report.fail(pluginSignatureCodeKeyFile, true, err.Error())
	}
	report.setKey(key)
	text, err := readPluginFile(script, pluginFileMaxBytes)
	if err != nil {
		report.Errors = append(report.Errors, pluginToolIssue{Stage: pluginToolStageFile, Code: pluginNotLoadedUnreadable, Detail: err.Error(), tool: true})
		return report, pluginToolExitToolError
	}
	manifest, _, err := parsePluginFile(text, pluginManifestOptions{})
	if err != nil {
		report.Errors = append(report.Errors, pluginManifestIssue(err))
		return report, pluginToolExitRejected
	}
	if manifest.PublicKey != report.PublicKey {
		return report.fail(pluginSignatureCodeKeyMismatch, false,
			fmt.Sprintf("the manifest's publicKey must be this key's public key: \"publicKey\": %q", report.PublicKey))
	}
	signed := signPluginText(text, key)
	if len(signed) > pluginFileMaxBytes {
		report.Errors = append(report.Errors, pluginToolIssue{Stage: pluginToolStageManifest, Code: pluginManifestRuleFileSize,
			Detail: fmt.Sprintf("the signed file is %d bytes, the limit is %d", len(signed), pluginFileMaxBytes)})
		return report, pluginToolExitRejected
	}
	if out == "" {
		out = script
	}
	if err := errors.Join(writeFileAtomicUnlogged(out, signed), os.Chmod(out, 0o644)); err != nil {
		report.Errors = append(report.Errors, pluginToolIssue{Stage: pluginToolStageFile, Code: pluginNotLoadedUnreadable, Detail: err.Error(), tool: true})
		return report, pluginToolExitToolError
	}
	digest := sha256.Sum256(signed)
	report.OK, report.File, report.SHA256, report.Bytes = true, out, hex.EncodeToString(digest[:]), len(signed)
	return report, pluginToolExitOK
}

const pluginSignUsage = "usage: lyrimuse-engine plugin-sign --new-key <key file> | plugin-sign --key <key file> [--out <file>] <script>"

func runPluginSignCLI(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("plugin-sign", flag.ContinueOnError)
	fs.SetOutput(stderr)
	var newKey, keyPath, out string
	fs.StringVar(&newKey, "new-key", "", "生成一把新的 Ed25519 私钥写进这个文件(已有同名文件时不覆盖)")
	fs.StringVar(&keyPath, "key", "", "签名用的私钥文件(PKCS#8 PEM)")
	fs.StringVar(&out, "out", "", "签好的脚本写到这个文件;不给就写回原文件")
	files, err := pluginToolArgs(fs, args)
	var report pluginSignReport
	var code int
	switch {
	case err == nil && newKey != "" && keyPath == "" && out == "" && len(files) == 0:
		report, code = pluginNewSigningKey(newKey)
	case err == nil && newKey == "" && keyPath != "" && len(files) == 1:
		report, code = pluginSign(keyPath, files[0], out)
	default:
		report = pluginSignReport{Errors: []pluginToolIssue{{Stage: pluginToolStageUsage, Code: pluginToolStageUsage, Detail: pluginSignUsage, tool: true}}}
		code = pluginToolExitToolError
	}
	writePluginToolReport(stdout, report)
	return code
}
