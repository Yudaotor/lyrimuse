package main

import (
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
)

// 歌词源插件的更新签名:清单的 publicKey 和脚本文件最后那一行签名怎么认、怎么验。签名是 Ed25519,签的是签名行之前的
// 全部字节(含签名行前面那个换行)。引擎只在 plugin-validate 里验「脚本跟它自己声明的公钥对不对得上」,给脚本作者和
// 添加面板看;「跟第一次安装时记下的公钥是不是同一把」由 App 判(Core LyricPluginSignature),加载时的把关不看签名。
// 见 09 章决策 495。

const (
	// pluginSignatureMarker:签名行的开头。有这个开头、后面却不是 pluginSignaturePrefix 加一段合规签名的,按写坏了算。
	pluginSignatureMarker = "// @lyrimuse-signature"
	// pluginSignaturePrefix:签名行里签名之前的部分,后面紧跟 64 字节签名的标准 base64(88 个字符)。
	pluginSignaturePrefix = pluginSignatureMarker + " ed25519:"
)

// 一份脚本的签名状态(pluginValidateReport.Signature)。
const (
	pluginSignatureValid   = "valid"   // 清单有 publicKey,签名行对得上
	pluginSignatureInvalid = "invalid" // 清单有 publicKey,签名行写坏了或对不上
	pluginSignatureMissing = "missing" // 清单有 publicKey,文件末尾没有签名行
	pluginSignatureUnused  = "unused"  // 文件末尾有签名行,清单却没有 publicKey:不验,当没有
)

// parsePluginPublicKey 解清单的 publicKey:32 字节 Ed25519 公钥的标准 base64(带填充,44 个字符,不许有多余的位)。
func parsePluginPublicKey(text string) (ed25519.PublicKey, bool) {
	raw, ok := pluginStrictBase64(text, ed25519.PublicKeySize)
	return ed25519.PublicKey(raw), ok
}

// pluginStrictBase64 解一段恰好编码 size 字节的标准 base64:长度要对(解码器自己会跳过换行,这里不许),带填充,
// 末尾没有多余的位。
func pluginStrictBase64(text string, size int) ([]byte, bool) {
	if len(text) != base64.StdEncoding.EncodedLen(size) {
		return nil, false
	}
	raw, err := base64.StdEncoding.Strict().DecodeString(text)
	if err != nil || len(raw) != size {
		return nil, false
	}
	return raw, true
}

// pluginKeyFingerprint:公钥的指纹,32 字节公钥的 sha256(十六进制小写)。
func pluginKeyFingerprint(key ed25519.PublicKey) string {
	digest := sha256.Sum256(key)
	return hex.EncodeToString(digest[:])
}

// splitPluginSignature 把脚本全文拆成被签的那一段和签名。签名行必须是文件的最后一行(后面最多一个换行),顶着行首写:
// `// @lyrimuse-signature ed25519:<签名的 base64>`。最后一行不是签名行(不以 pluginSignatureMarker 加空格开头)时
// signature 为 nil、message 是全文;是签名行但写坏了(算法不认识、base64 不对、长度不对)时 malformed 为真。
// Core 的 LyricPluginSignature.split 是同一套拆法,两边要同步改。
func splitPluginSignature(text []byte) (message, signature []byte, malformed bool) {
	end := len(text)
	if end > 0 && text[end-1] == '\n' {
		end--
	}
	if end > 0 && text[end-1] == '\r' {
		end--
	}
	start := bytes.LastIndexByte(text[:end], '\n') + 1
	line := text[start:end]
	rest, marked := bytes.CutPrefix(line, []byte(pluginSignatureMarker))
	if !marked || (len(rest) > 0 && rest[0] != ' ') {
		return text, nil, false
	}
	encoded, ok := bytes.CutPrefix(line, []byte(pluginSignaturePrefix))
	if !ok {
		return text[:start], nil, true
	}
	raw, ok := pluginStrictBase64(string(encoded), ed25519.SignatureSize)
	if !ok {
		return text[:start], nil, true
	}
	return text[:start], raw, false
}

// pluginSignatureState:脚本全文对着清单的 publicKey(校验过的写法,没声明是空串)是哪种签名状态;没声明公钥、也没有
// 签名行时是空串。detail 是给人看的说明。
func pluginSignatureState(text []byte, publicKey string) (state, detail string) {
	message, signature, malformed := splitPluginSignature(text)
	signed := signature != nil || malformed
	if publicKey == "" {
		if signed {
			return pluginSignatureUnused, "the file ends with a signature line, but the manifest has no publicKey; the signature is ignored"
		}
		return "", ""
	}
	key, ok := parsePluginPublicKey(publicKey)
	switch {
	case !ok:
		return pluginSignatureInvalid, "publicKey is not an Ed25519 public key"
	case malformed:
		return pluginSignatureInvalid, "the last line must be `" + pluginSignaturePrefix + "<signature>`, with the 64-byte signature in standard base64"
	case signature == nil:
		return pluginSignatureMissing, "the manifest has a publicKey, so the file must end with a `" + pluginSignatureMarker + "` line"
	case !ed25519.Verify(key, message, signature):
		return pluginSignatureInvalid, "the signature does not match the file and the manifest's publicKey"
	}
	return pluginSignatureValid, ""
}

// signPluginText 给脚本全文签名:去掉末尾已有的签名行,被签的那一段不以换行结尾时补一个,再接上新的签名行。
func signPluginText(text []byte, key ed25519.PrivateKey) []byte {
	message, _, _ := splitPluginSignature(text)
	message = bytes.Clone(message)
	if len(message) > 0 && message[len(message)-1] != '\n' {
		message = append(message, '\n')
	}
	signature := ed25519.Sign(key, message)
	return append(message, []byte(pluginSignaturePrefix+base64.StdEncoding.EncodeToString(signature)+"\n")...)
}
