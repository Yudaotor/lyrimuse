package pluginhost

import (
	"bytes"
	"compress/flate"
	"compress/gzip"
	"compress/zlib"
	"crypto/aes"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/text/encoding/simplifiedchinese"
)

// 宿主基础件(crypto、TextDecoder 的几种编码、ctx.zlib、ctx.xml)的用例。脚本算出的值经 valuePlugin 交回来。

// basicsHelpers 是这些用例的脚本开头都带的几个小函数。
const basicsHelpers = `
	const hex = (buf) => Array.from(new Uint8Array(buf)).map((b) => b.toString(16).padStart(2, "0")).join("");
	const unhex = (s) => new Uint8Array((s.match(/../g) || []).map((h) => parseInt(h, 16)));
	const utf8 = (s) => new TextEncoder().encode(s);
	const failure = async (f) => { try { await f(); return "ok"; } catch (e) { return e.name; } };
`

func basics(t *testing.T, body string) any {
	t.Helper()
	return evaluate(t, basicsHelpers+body)
}

func wantList(t *testing.T, got any, want ...any) {
	t.Helper()
	list, _ := got.([]any)
	if len(list) != len(want) {
		t.Fatalf("got %d values, want %d: %v", len(list), len(want), got)
	}
	for i := range want {
		if fmt.Sprint(list[i]) != fmt.Sprint(want[i]) {
			t.Errorf("value %d: got %v, want %v", i, list[i], want[i])
		}
	}
}

func TestCryptoDigest(t *testing.T) {
	t.Parallel()
	got := basics(t, `const abc = utf8("abc");
		const padded = new Uint8Array([9, 9, 0x61, 0x62, 0x63, 9]);
		const pending = crypto.subtle.digest("SHA-256", abc);
		const sha256 = await pending;
		return [
			hex(await crypto.subtle.digest("SHA-1", abc)), hex(sha256),
			hex(await crypto.subtle.digest("SHA-384", abc)), hex(await crypto.subtle.digest("SHA-512", abc)),
			hex(await crypto.subtle.digest("sha-256", new Uint8Array(0))),
			hex(await crypto.subtle.digest({ name: "Sha-256" }, abc.buffer)),
			hex(await crypto.subtle.digest("SHA-256", padded.subarray(2, 5))),
			hex(await crypto.subtle.digest("SHA-256", new DataView(padded.buffer, 2, 3))),
			typeof pending.then, sha256 instanceof ArrayBuffer, sha256.byteLength,
			await failure(() => crypto.subtle.digest("MD5", abc)), await failure(() => crypto.subtle.digest("SHA-224", abc)),
			await failure(() => crypto.subtle.digest("SHA-256", "abc")), await failure(() => crypto.subtle.digest(256, abc)),
			await failure(() => crypto.subtle.digest({ hash: "SHA-256" }, abc)),
		];`)
	const sha256abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
	wantList(t, got,
		"a9993e364706816aba3e25717850c26c9cd0d89d", sha256abc,
		"cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7",
		"ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
		"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
		sha256abc, sha256abc, sha256abc,
		"function", true, 32,
		"NotSupportedError", "NotSupportedError", "TypeError", "TypeError", "TypeError")
}

func TestCryptoHMAC(t *testing.T) {
	t.Parallel()
	got := basics(t, `const data = utf8("what do ya want for nothing?");
		const raw = utf8("Jefe");
		const key = (hash, usages) => crypto.subtle.importKey("raw", raw, { name: "HMAC", hash }, false, usages || ["sign", "verify"]);
		const k256 = await key("SHA-256");
		const signature = await crypto.subtle.sign("HMAC", k256, data);
		const tampered = new Uint8Array(signature.slice(0));
		tampered[31] ^= 1;
		const described = [k256.type, k256.extractable, k256.algorithm.name, k256.algorithm.hash.name, k256.algorithm.length, k256.usages.join()];
		// 导入之后改原来那份字节、改密钥对象,都影响不到密钥。
		const source = utf8("Jefe");
		const copied = await crypto.subtle.importKey("raw", source, { name: "HMAC", hash: "SHA-256" }, true, ["sign", "sign"]);
		source.fill(0);
		copied.algorithm.name = "AES-GCM";
		copied.usages.push("verify");
		// length:只用密钥的前 30 位,最后一个字节的低两位清零。
		const cut = await crypto.subtle.importKey("raw", new Uint8Array([0x4a, 0x65, 0x66, 0xff]), { name: "HMAC", hash: "SHA-256", length: 30 }, false, ["sign"]);
		const same = await crypto.subtle.importKey("raw", new Uint8Array([0x4a, 0x65, 0x66, 0xfc]), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
		const aes = await crypto.subtle.importKey("raw", new Uint8Array(16), "AES-GCM", false, ["encrypt"]);
		const importing = (format, bytes, algorithm, usages) => failure(() => crypto.subtle.importKey(format, bytes, algorithm, false, usages));
		return [
			hex(await crypto.subtle.sign({ name: "hmac" }, await key("SHA-1"), data)), hex(signature),
			hex(await crypto.subtle.sign("HMAC", await key({ name: "sha-512" }), data)),
			await crypto.subtle.verify("HMAC", k256, signature, data), await crypto.subtle.verify("HMAC", k256, tampered, data),
			await crypto.subtle.verify("HMAC", k256, signature.slice(0, 31), data), await crypto.subtle.verify("HMAC", k256, signature, utf8("other")),
			described.join(" "),
			hex(await crypto.subtle.sign("HMAC", copied, data)) === hex(signature), copied.algorithm.name, copied.usages.join(), copied.extractable,
			hex(await crypto.subtle.sign("HMAC", cut, data)) === hex(await crypto.subtle.sign("HMAC", same, data)), cut.algorithm.length,
			await importing("raw", raw, { name: "HMAC", hash: "SHA-256" }, []), await importing("raw", raw, { name: "HMAC", hash: "SHA-256" }, ["encrypt"]),
			await importing("jwk", raw, { name: "HMAC", hash: "SHA-256" }, ["sign"]), await importing("raw", new Uint8Array(0), { name: "HMAC", hash: "SHA-256" }, ["sign"]),
			await importing("raw", raw, { name: "HMAC", hash: "MD5" }, ["sign"]), await importing("raw", raw, { name: "HMAC" }, ["sign"]),
			await importing("raw", raw, { name: "HMAC", hash: "SHA-256", length: 40 }, ["sign"]), await importing("raw", raw, { name: "HMAC", hash: "SHA-256", length: 24 }, ["sign"]),
			await importing("raw", raw, "RSA-OAEP", ["encrypt"]), await importing("raw", "Jefe", { name: "HMAC", hash: "SHA-256" }, ["sign"]),
			await importing("raw", raw, { name: "HMAC", hash: "SHA-256" }, "sign"),
			await failure(async () => crypto.subtle.sign("HMAC", await key("SHA-256", ["verify"]), data)),
			await failure(async () => crypto.subtle.verify("HMAC", await key("SHA-256", ["sign"]), signature, data)),
			await failure(() => crypto.subtle.sign("HMAC", aes, data)), await failure(() => crypto.subtle.sign("RSASSA-PKCS1-v1_5", k256, data)),
			await failure(() => crypto.subtle.sign("AES-GCM", k256, data)), await failure(() => crypto.subtle.verify("AES-CBC", k256, signature, data)),
			await failure(() => crypto.subtle.sign("HMAC", { algorithm: { name: "HMAC" }, usages: ["sign"] }, data)),
			await failure(() => new CryptoKey()), Object.isFrozen(k256),
		];`)
	const mac256 = "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
	wantList(t, got,
		"effcdf6ae5eb2fa2d27416d5f184df9c259a7c79", mac256,
		"164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737",
		true, false, false, false,
		"secret false HMAC SHA-256 32 sign,verify",
		true, "HMAC", "sign", true,
		true, 30,
		"SyntaxError", "SyntaxError", "NotSupportedError", "DataError", "NotSupportedError", "TypeError", "DataError", "DataError",
		"NotSupportedError", "TypeError", "TypeError",
		"InvalidAccessError", "InvalidAccessError", "InvalidAccessError", "NotSupportedError", "NotSupportedError", "NotSupportedError", "TypeError", "TypeError", true)
}

func TestCryptoAESGCM(t *testing.T) {
	t.Parallel()
	got := basics(t, `const key = await crypto.subtle.importKey("raw", new Uint8Array(16), { name: "AES-GCM" }, false, ["encrypt", "decrypt"]);
		const iv = new Uint8Array(12);
		const zeros = new Uint8Array(16);
		const sealed = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, zeros);
		const aad = utf8("header");
		const k256 = await crypto.subtle.importKey("raw", unhex("00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"), "aes-gcm", false, ["encrypt", "decrypt"]);
		const withAAD = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: aad }, k256, utf8("lyrics"));
		const short = await crypto.subtle.encrypt({ name: "AES-GCM", iv, tagLength: 96 }, key, zeros);
		const longIV = new Uint8Array(13).fill(7);
		const odd = await crypto.subtle.encrypt({ name: "AES-GCM", iv: longIV }, key, utf8("x"));
		const broken = new Uint8Array(sealed.slice(0));
		broken[3] ^= 1;
		const empty = await crypto.subtle.decrypt({ name: "AES-GCM", iv }, key, await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, new Uint8Array(0)));
		const opening = (params, k, bytes) => failure(() => crypto.subtle.decrypt(Object.assign({ name: "AES-GCM" }, params), k, bytes));
		return [
			hex(sealed), hex(await crypto.subtle.decrypt({ name: "AES-GCM", iv }, key, sealed)),
			new TextDecoder().decode(await crypto.subtle.decrypt({ name: "AES-GCM", iv, additionalData: aad }, k256, withAAD)),
			hex(short), hex(await crypto.subtle.decrypt({ name: "AES-GCM", iv, tagLength: 96 }, key, short)),
			new TextDecoder().decode(await crypto.subtle.decrypt({ name: "AES-GCM", iv: longIV }, key, odd)),
			empty instanceof ArrayBuffer, empty.byteLength, k256.algorithm.length, key.algorithm.name,
			await opening({ iv }, key, broken), await opening({ iv, additionalData: utf8("other") }, k256, withAAD), await opening({ iv }, k256, withAAD),
			await opening({ iv }, key, new Uint8Array(15)), await opening({ iv: new Uint8Array(0) }, key, sealed), await opening({}, key, sealed),
			await opening({ iv: longIV, tagLength: 96 }, key, sealed), await opening({ iv, tagLength: 32 }, key, sealed), await opening({ iv, tagLength: 100 }, key, sealed),
			await failure(() => crypto.subtle.encrypt({ name: "AES-CBC", iv: zeros }, key, zeros)),
			await failure(() => crypto.subtle.encrypt({ name: "HMAC" }, key, zeros)),
			await failure(async () => crypto.subtle.encrypt({ name: "AES-GCM", iv }, await crypto.subtle.importKey("raw", zeros, "AES-GCM", false, ["decrypt"]), zeros)),
			await failure(async () => crypto.subtle.decrypt({ name: "AES-GCM", iv }, await crypto.subtle.importKey("raw", zeros, "AES-GCM", false, ["decrypt"]), sealed)),
			await failure(async () => crypto.subtle.decrypt({ name: "AES-GCM", iv }, await crypto.subtle.importKey("raw", zeros, "AES-GCM", false, ["encrypt"]), sealed)),
			await failure(() => crypto.subtle.importKey("raw", new Uint8Array(15), "AES-GCM", false, ["encrypt"])),
			await failure(() => crypto.subtle.importKey("raw", zeros, "AES-GCM", false, ["sign"])),
			(await crypto.subtle.importKey("raw", zeros, "AES-GCM", false, ["wrapKey", "encrypt"])).usages.join(),
		];`)
	const tag = "ab6e47d42cec13bdf53a67b21257bddf"
	wantList(t, got,
		"0388dace60b6a392f328c2b971b2fe78"+tag, strings.Repeat("00", 16),
		"lyrics",
		"0388dace60b6a392f328c2b971b2fe78"+tag[:24], strings.Repeat("00", 16),
		"x",
		true, 0, 256, "AES-GCM",
		"OperationError", "OperationError", "OperationError",
		"OperationError", "OperationError", "TypeError",
		"NotSupportedError", "NotSupportedError", "OperationError",
		"InvalidAccessError", "NotSupportedError", "InvalidAccessError", "ok", "InvalidAccessError", "DataError", "SyntaxError",
		"wrapKey,encrypt")
}

func TestCryptoAESCBC(t *testing.T) {
	t.Parallel()
	got := basics(t, `const raw = unhex("2b7e151628aed2a6abf7158809cf4f3c");
		const key = await crypto.subtle.importKey("raw", raw, "AES-CBC", false, ["encrypt", "decrypt"]);
		const iv = unhex("000102030405060708090a0b0c0d0e0f");
		const block = unhex("6bc1bee22e409f96e93d7e117393172a");
		const sealed = await crypto.subtle.encrypt({ name: "AES-CBC", iv }, key, block);
		const lengths = [];
		for (const n of [0, 1, 15, 16, 17, 33]) {
			const plain = new Uint8Array(n).fill(n);
			const out = await crypto.subtle.encrypt({ name: "AES-CBC", iv }, key, plain);
			lengths.push(out.byteLength + ":" + (hex(await crypto.subtle.decrypt({ name: "AES-CBC", iv }, key, out)) === hex(plain)));
		}
		// 只解第一块:解出来就是原文那 16 个字节,拿它最后几个字节当填充来核对。
		const firstBlockOf = async (tail) => {
			const plain = new Uint8Array(16);
			plain.set(tail, 16 - tail.length);
			const out = await crypto.subtle.encrypt({ name: "AES-CBC", iv }, key, plain);
			return out.slice(0, 16);
		};
		const padding = async (tail) => {
			try { return (await crypto.subtle.decrypt({ name: "AES-CBC", iv }, key, await firstBlockOf(tail))).byteLength; } catch (e) { return e.name; }
		};
		const big = await crypto.subtle.importKey("raw", new Uint8Array(32).fill(3), "AES-CBC", false, ["encrypt", "decrypt"]);
		const mid = await crypto.subtle.importKey("raw", new Uint8Array(24).fill(3), "AES-CBC", false, ["encrypt", "decrypt"]);
		const roundTrip = async (k) => new TextDecoder().decode(await crypto.subtle.decrypt({ name: "AES-CBC", iv }, k, await crypto.subtle.encrypt({ name: "AES-CBC", iv }, k, utf8("lyrics"))));
		return [
			hex(sealed), lengths.join(" "),
			await padding([1]), await padding([2, 2]), await padding([0]), await padding([17]), await padding([2, 3]), await padding(new Array(16).fill(16)),
			await roundTrip(mid), await roundTrip(big), mid.algorithm.length,
			await failure(() => crypto.subtle.encrypt({ name: "AES-CBC", iv: new Uint8Array(15) }, key, block)),
			await failure(() => crypto.subtle.encrypt({ name: "AES-CBC" }, key, block)),
			await failure(() => crypto.subtle.decrypt({ name: "AES-CBC", iv }, key, new Uint8Array(17))),
			await failure(() => crypto.subtle.decrypt({ name: "AES-CBC", iv }, key, new Uint8Array(0))),
			await failure(() => crypto.subtle.decrypt({ name: "AES-GCM", iv }, key, sealed)),
		];`)
	wantList(t, got,
		"7649abac8119b246cee98e9b12e9197d8964e0b149c10b7b682e6e39aaeb731c", "16:true 16:true 16:true 32:true 32:true 48:true",
		15, 14, "OperationError", "OperationError", "OperationError", 0,
		"lyrics", "lyrics", 192,
		"OperationError", "TypeError", "OperationError", "OperationError", "InvalidAccessError")
}

func TestCryptoAESCTR(t *testing.T) {
	t.Parallel()
	key, _ := hex.DecodeString("2b7e151628aed2a6abf7158809cf4f3c")
	block, err := aes.NewCipher(key)
	if err != nil {
		t.Fatal(err)
	}
	// keystream:几个计数块各自加密出来的密钥流接在一起(原文全是 0 时密文就是它)。
	keystream := func(counters ...string) string {
		var out []byte
		for _, c := range counters {
			in, _ := hex.DecodeString(c)
			sealed := make([]byte, 16)
			block.Encrypt(sealed, in)
			out = append(out, sealed...)
		}
		return hex.EncodeToString(out)
	}
	got := basics(t, `const key = await crypto.subtle.importKey("raw", unhex("2b7e151628aed2a6abf7158809cf4f3c"), "AES-CTR", false, ["encrypt", "decrypt"]);
		const counter = unhex("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff");
		const block = unhex("6bc1bee22e409f96e93d7e117393172a");
		const sealed = await crypto.subtle.encrypt({ name: "AES-CTR", counter, length: 64 }, key, block);
		const edge = unhex("aaaaaaaaaaaaaaaaaaaaaaaaaaaaffff");
		const zeros = new Uint8Array(40);
		const stream = async (length, data) => hex(await crypto.subtle.encrypt({ name: "AES-CTR", counter: edge, length }, key, data || zeros));
		const sealing = (params, data) => failure(() => crypto.subtle.encrypt(Object.assign({ name: "AES-CTR", counter }, params), key, data || block));
		return [
			hex(sealed), hex(await crypto.subtle.decrypt({ name: "AES-CTR", counter, length: 64 }, key, sealed)),
			await stream(8), await stream(16), await stream(128), await stream(4, new Uint8Array(0)),
			await stream(1, new Uint8Array(32)), await sealing({ counter: edge, length: 1 }, new Uint8Array(33)),
			await sealing({ length: 0 }), await sealing({ length: 129 }), await sealing({ length: 1.5 }), await sealing({}),
			await sealing({ counter: new Uint8Array(15), length: 64 }), await sealing({ counter: undefined, length: 64 }),
		];`)
	wantList(t, got,
		"874d6191b620e3261bef6864990db6ce", "6bc1bee22e409f96e93d7e117393172a",
		// 只有最低 8 位在计数:ff 之后回到 00,前面的不进位。
		keystream("aaaaaaaaaaaaaaaaaaaaaaaaaaaaffff", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaff00", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaff01")[:80],
		keystream("aaaaaaaaaaaaaaaaaaaaaaaaaaaaffff", "aaaaaaaaaaaaaaaaaaaaaaaaaaaa0000", "aaaaaaaaaaaaaaaaaaaaaaaaaaaa0001")[:80],
		keystream("aaaaaaaaaaaaaaaaaaaaaaaaaaaaffff", "aaaaaaaaaaaaaaaaaaaaaaaaaaab0000", "aaaaaaaaaaaaaaaaaaaaaaaaaaab0001")[:80],
		"",
		// 只有 1 位在计数:两块用完两个计数值;第三块就重复了,不许。
		keystream("aaaaaaaaaaaaaaaaaaaaaaaaaaaaffff", "aaaaaaaaaaaaaaaaaaaaaaaaaaaafffe"), "OperationError",
		"OperationError", "OperationError", "OperationError", "OperationError",
		"OperationError", "TypeError")
}

func TestCryptoRandom(t *testing.T) {
	t.Parallel()
	got := basics(t, `const bytes = new Uint8Array(48);
		const view = new Uint32Array(bytes.buffer, 16, 4);
		const returned = crypto.getRandomValues(view);
		const filled = (from, to) => bytes.slice(from, to).some((b) => b !== 0);
		const shape = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
		const uuids = Array.from({ length: 64 }, () => crypto.randomUUID());
		const each = [Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array, Int32Array, Uint32Array, BigInt64Array, BigUint64Array]
			.map((type) => { const array = crypto.getRandomValues(new type(8)); return new Uint8Array(array.buffer).some((b) => b !== 0); });
		crypto.subtle = null;
		crypto.getRandomValues = null;
		return [
			returned === view, filled(0, 16), filled(16, 32), filled(32, 48), each.join(),
			crypto.getRandomValues(new Uint8Array(65536)).length,
			await failure(() => crypto.getRandomValues(new Uint8Array(65537))), await failure(() => crypto.getRandomValues(new Float64Array(4))),
			await failure(() => crypto.getRandomValues(new ArrayBuffer(8))), await failure(() => crypto.getRandomValues([1, 2])),
			uuids.every((id) => shape.test(id)), new Set(uuids).size, typeof crypto.subtle.digest, Object.isFrozen(crypto), Object.isFrozen(crypto.subtle),
		];`)
	wantList(t, got,
		true, false, true, false, "true,true,true,true,true,true,true,true,true",
		65536, "QuotaExceededError", "TypeMismatchError", "TypeMismatchError", "TypeMismatchError",
		true, 64, "function", true, true)
}

func TestTextDecoderLegacyEncodings(t *testing.T) {
	t.Parallel()
	got := basics(t, `const decode = (label, bytes, options) => new TextDecoder(label, options).decode(unhex(bytes));
		const strict = (label, bytes) => failure(() => decode(label, bytes, { fatal: true }));
		const points = (text) => Array.from(text).map((c) => c.codePointAt(0).toString(16)).join(" ");
		const padded = unhex("ffc4e3bac3ff");
		return [
			decode("gbk", "c4e3bac3"), decode(" GB2312\n", "d6bda8a6"), decode("x-gbk", "80"), points(decode("gbk", "9439fc36")),
			decode("big5", "a741a66e"), decode("Big5-HKSCS", "ba71b5fc"),
			decode("utf-16le", "680069003dd800de"), decode("utf-16", "fffe6800"), points(decode("ucs-2", "fffe6800", { ignoreBOM: true })),
			new TextDecoder("chinese").encoding, new TextDecoder("csbig5").encoding, new TextDecoder("unicode").encoding, new TextDecoder("UTF8").encoding,
			new TextDecoder("gbk").decode(padded.subarray(1, 5)), new TextDecoder("gbk").decode(new DataView(padded.buffer, 1, 4)), new TextDecoder("gbk").decode(padded.buffer.slice(1, 5)),
			new TextDecoder("big5").decode(), new TextDecoder("utf-16le").decode(new Uint8Array(0)),
			// 解不了的字节:默认换成 U+FFFD,fatal 时抛 TypeError。
			points(decode("gbk", "61ff62")), points(decode("gbk", "c4")), points(decode("big5", "61ff62")),
			points(decode("utf-16le", "6100" + "00d8" + "6200")), points(decode("utf-16le", "610062")), points(decode("utf-16le", "00dc")),
			await strict("gbk", "61ff62"), await strict("gbk", "c4"), await strict("big5", "61ff62"), await strict("big5", "a741"),
			await strict("utf-16le", "00d86200"), await strict("utf-16le", "610062"), await strict("utf-16le", "3dd800de"),
			// 合法地编出来的 U+FFFD:UTF-16LE 分得清,照常解;gbk 分不清,fatal 时按解不了算。
			await strict("utf-16le", "fdff"), points(decode("utf-16le", "fdff", { fatal: true })), await strict("gbk", "8431a437"), points(decode("gbk", "8431a437")),
			...await Promise.all(["shift_jis", "euc-kr", "gb18030", "utf-16be", "latin1", "windows-1252", "", "gbk2"].map((label) => failure(() => new TextDecoder(label)))),
			await failure(() => new TextDecoder("gbk").decode(unhex("c4e3"), { stream: true })), await failure(() => new TextDecoder("gbk").decode("c4e3")),
		];`)
	wantList(t, got,
		"你好", "纸é", "€", "1f600",
		"你好", "歌詞",
		"hi😀", "h", "feff 68",
		"gbk", "big5", "utf-16le", "utf-8",
		"你好", "你好", "你好",
		"", "",
		"61 fffd 62", "fffd", "61 fffd 62",
		"61 fffd 62", "61 fffd", "fffd",
		"TypeError", "TypeError", "TypeError", "ok",
		"TypeError", "TypeError", "ok",
		"ok", "fffd", "TypeError", "fffd",
		"RangeError", "RangeError", "RangeError", "RangeError", "RangeError", "RangeError", "RangeError", "RangeError",
		"TypeError", "TypeError")
}

// deflated 把 data 压成三种格式,各自的 base64。
func deflated(t *testing.T, data []byte) (zlibText, rawText, gzipText string) {
	t.Helper()
	pack := func(wrap func(io.Writer) io.WriteCloser) string {
		var buf bytes.Buffer
		w := wrap(&buf)
		if _, err := w.Write(data); err != nil {
			t.Fatal(err)
		}
		if err := w.Close(); err != nil {
			t.Fatal(err)
		}
		return base64.StdEncoding.EncodeToString(buf.Bytes())
	}
	zlibText = pack(func(w io.Writer) io.WriteCloser { return zlib.NewWriter(w) })
	rawText = pack(func(w io.Writer) io.WriteCloser {
		fw, err := flate.NewWriter(w, flate.BestCompression)
		if err != nil {
			t.Fatal(err)
		}
		return fw
	})
	gzipText = pack(func(w io.Writer) io.WriteCloser { return gzip.NewWriter(w) })
	return zlibText, rawText, gzipText
}

const inflateHelpers = `
	const bytesOf = (text) => Uint8Array.from(atob(text), (c) => c.charCodeAt(0));
	const inflating = (bytes, options) => failure(() => ctx.zlib.inflate(bytes, options));
`

func TestInflate(t *testing.T) {
	t.Parallel()
	payload := strings.Repeat("Paper lanterns in the rain\n", 100)
	zlibText, rawText, gzipText := deflated(t, []byte(payload))
	got := basics(t, inflateHelpers+fmt.Sprintf(`const packed = { zlib: bytesOf(%q), "deflate-raw": bytesOf(%q), gzip: bytesOf(%q) };
		const pending = ctx.zlib.inflate(packed.zlib, { format: "zlib" });
		const out = await pending;
		const text = async (format, options) => new TextDecoder().decode(await ctx.zlib.inflate(packed[format], Object.assign({ format }, options)));
		const padded = new Uint8Array(packed.gzip.length + 2);
		padded.set(packed.gzip, 1);
		return [
			typeof pending.then, out instanceof Uint8Array, out.length,
			(await text("zlib")) === (await text("deflate-raw")) && (await text("gzip")) === new TextDecoder().decode(out), (await text("gzip")).slice(0, 27),
			(await ctx.zlib.inflate(packed.zlib.buffer, { format: "zlib" })).length, (await ctx.zlib.inflate(padded.subarray(1, padded.length - 1), { format: "gzip" })).length,
			(await text("gzip", { maxBytes: 2700 })).length, (await text("gzip", { maxBytes: 2700.9 })).length, (await text("gzip", { maxBytes: 1e12 })).length,
			await inflating(packed.gzip, { format: "gzip", maxBytes: 2699 }), await inflating(packed.gzip, { format: "gzip", maxBytes: 2699.9 }), await inflating(packed.zlib, { format: "zlib", maxBytes: 1 }),
			await inflating(packed.zlib, { format: "gzip" }), await inflating(packed.gzip, { format: "deflate-raw" }), await inflating(packed.gzip.subarray(0, 40), { format: "gzip" }),
			await inflating(new Uint8Array(0), { format: "zlib" }), await inflating(utf8("not compressed at all"), { format: "zlib" }),
			await inflating(packed.zlib), await inflating(packed.zlib, {}), await inflating(packed.zlib, { format: "br" }), await inflating(packed.zlib, { format: "deflate" }),
			await inflating(packed.zlib, { format: "zlib", maxBytes: 0 }), await inflating(packed.zlib, { format: "zlib", maxBytes: "many" }),
			await inflating("eJw=", { format: "zlib" }),
		];`, zlibText, rawText, gzipText))
	wantList(t, got,
		"function", true, 2700,
		true, "Paper lanterns in the rain\n",
		2700, 2700,
		2700, 2700, 2700,
		"RangeError", "RangeError", "RangeError",
		"DataError", "DataError", "DataError",
		"DataError", "DataError",
		"TypeError", "TypeError", "TypeError", "TypeError",
		"TypeError", "TypeError",
		"TypeError")
}

// 输出上限是宿主定的:脚本给的 maxBytes 只能往小里调。超了当场停,不把整份解完。
func TestInflateOutputIsCapped(t *testing.T) {
	t.Parallel()
	if productionLimits.maxInflateBytes != 8<<20 {
		t.Fatalf("production cap is %d bytes", productionLimits.maxInflateBytes)
	}
	_, _, bomb := deflated(t, make([]byte, 64<<20))
	_, _, fits := deflated(t, make([]byte, 1000))
	_, _, over := deflated(t, make([]byte, 1001))
	// 这里看的是输出上限,不是执行时间:带竞态检测、机器又忙时,解那份炸弹的 base64 自己就能拖过一秒。
	h := startInProcess(t, func(o *serverOptions) { o.limits.maxInflateBytes, o.limits.jsTimePerCall = 1000, time.Hour })
	h.ready(valuePlugin(map[string]string{"x": basicsHelpers + inflateHelpers + fmt.Sprintf(`
		const started = Date.now();
		const refused = await inflating(bytesOf(%q), { format: "gzip", maxBytes: 1e9 });
		return [refused, (await ctx.zlib.inflate(bytesOf(%q), { format: "gzip" })).length, await inflating(bytesOf(%q), { format: "gzip" }),
			await inflating(bytesOf(%q), { format: "gzip", maxBytes: 5000 }), (await ctx.zlib.inflate(bytesOf(%q), { format: "gzip", maxBytes: 5000 })).length];`,
		bomb, fits, over, over, fits)}))
	wantList(t, h.value(h.search("x")), "RangeError", 1000, "RangeError", "RangeError", 1000)
}

const sampleXML = `<?xml version="1.0" encoding="GBK"?>
<!-- a comment -->
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xml:lang="en">
  <body><div><p begin="1.0s" end="2.5s" ttm:agent="v1">Paper &amp; <span>lan</span><![CDATA[<terns>]]> &#x7EB8;&#233;</p><p begin="3s"/></div></body>
</tt>
`

func TestXMLParse(t *testing.T) {
	t.Parallel()
	got := basics(t, fmt.Sprintf(`const doc = ctx.xml.parse(%q);
		const root = doc.documentElement;
		const [first, second] = doc.getElementsByTagName("p");
		const div = root.children[0].children[0];
		first.tagName = "changed";
		first.extra = 1;
		root.children.length = 0;
		const parsing = (text) => failure(() => ctx.xml.parse(text));
		return [
			root.tagName, root.localName, root.attributes.map((a) => a.name + "=" + a.value).join(" "), root.getAttribute("xml:lang"), root.getAttribute("lang"),
			root.children.map((c) => c.tagName).join(), div.children.length, div.children[0] === first, root.children === root.children,
			first.textContent, first.getAttribute("ttm:agent"), first.getAttribute("agent"), first.children.map((c) => c.tagName + ":" + c.localName + ":" + c.textContent).join(),
			second.textContent, second.children.length, second.attributes.length, second.getAttribute("begin"),
			doc.getElementsByTagName("*").map((e) => e.tagName).join(), root.getElementsByTagName("*").length, doc.getElementsByTagName("tt").length,
			root.getElementsByTagName("tt").length, root.getElementsByTagName("span")[0].textContent, doc.getElementsByTagName("nope").length,
			first.tagName, typeof first.extra, Object.isFrozen(doc) && Object.isFrozen(root) && Object.isFrozen(root.children) && Object.isFrozen(root.attributes[0]),
			ctx.xml.parse("<a:b xmlns:a='urn:x'><a:c/>t</a:b>").documentElement.children[0].localName, ctx.xml.parse("<a> x <b/> y </a>").documentElement.textContent,
			await parsing("<a><b></a>"), await parsing(""), await parsing("<a/><b/>"), await parsing("text<a/>"), await parsing("<a>&nbsp;</a>"), await parsing("<a"),
			await parsing("<a></b>"), await parsing("<a><b/>"), await parsing(5), await parsing(), await failure(() => new (Object.getPrototypeOf(root).constructor)()),
			await failure(() => Object.getOwnPropertyDescriptor(Object.getPrototypeOf(root), "tagName").get.call({})),
		];`, sampleXML))
	wantList(t, got,
		"tt", "tt", "xmlns=http://www.w3.org/ns/ttml xmlns:ttm=http://www.w3.org/ns/ttml#metadata xml:lang=en", "en", nil,
		"body", 2, true, true,
		"Paper & lan<terns> 纸é", "v1", nil, "span:span:lan",
		"", 0, 1, "3s",
		"tt,body,div,p,span,p", 5, 1,
		0, "lan", 0,
		"p", "undefined", true,
		"c", " x  y ",
		"SyntaxError", "SyntaxError", "SyntaxError", "SyntaxError", "SyntaxError", "SyntaxError",
		"SyntaxError", "SyntaxError", "TypeError", "TypeError", "TypeError",
		"TypeError")
}

// 不认 DTD:DOCTYPE 整段跳过,里面声明的实体不展开(引用它就是解析错误),外部实体不读。
func TestXMLIgnoresTheDTD(t *testing.T) {
	t.Parallel()
	laughs := `<?xml version="1.0"?><!DOCTYPE lolz [<!ENTITY lol "lol"><!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">` +
		`<!ENTITY lol3 "&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;">]><lolz>&lol3;</lolz>`
	got := basics(t, fmt.Sprintf(`const parsing = (text) => failure(() => ctx.xml.parse(text));
		return [
			ctx.xml.parse('<!DOCTYPE a SYSTEM "file:///etc/passwd"><a>kept</a>').documentElement.textContent,
			ctx.xml.parse('<!DOCTYPE a [<!ENTITY x "boom"><!ENTITY xxe SYSTEM "file:///etc/passwd">]><a>kept &amp; safe</a>').documentElement.textContent,
			await parsing('<!DOCTYPE a [<!ENTITY x "boom">]><a>&x;</a>'),
			await parsing('<!DOCTYPE a [<!ENTITY xxe SYSTEM "file:///etc/passwd">]><a>&xxe;</a>'),
			await parsing(%q),
			await parsing('<!DOCTYPE a [<!ENTITY %% p SYSTEM "http://127.0.0.1:1/x.dtd"> %%p;]><a>&late;</a>'),
		];`, laughs))
	wantList(t, got, "kept", "kept & safe", "SyntaxError", "SyntaxError", "SyntaxError", "SyntaxError")
}

// 文档的字节数、嵌套层数、节点数(元素、属性、文本段都算)各有上限,到了就是 RangeError。
func TestXMLLimits(t *testing.T) {
	t.Parallel()
	if l := productionLimits; l.maxXMLBytes != 8<<20 || l.maxXMLDepth != 200 || l.maxXMLNodes != 100000 {
		t.Fatalf("production limits: %d bytes, depth %d, %d nodes", l.maxXMLBytes, l.maxXMLDepth, l.maxXMLNodes)
	}
	h := startInProcess(t, func(o *serverOptions) {
		o.limits.maxXMLBytes, o.limits.maxXMLDepth, o.limits.maxXMLNodes = 1000, 5, 20
	})
	h.ready(valuePlugin(map[string]string{"x": basicsHelpers + `
		const nested = (n) => "<a>".repeat(n) + "</a>".repeat(n);
		const outcome = (text) => { try { return ctx.xml.parse(text).getElementsByTagName("*").length; } catch (e) { return e.name + ": " + e.message; } };
		const sized = (n) => "<a>" + "x".repeat(n - 7) + "</a>";
		return [
			outcome(nested(5)), outcome(nested(6)),
			// 1 个根 + 19 个子元素 = 20 个节点;再多一个元素、一个属性、一段文本都超。
			outcome("<r>" + "<b/>".repeat(19) + "</r>"), outcome("<r>" + "<b/>".repeat(20) + "</r>"),
			outcome("<r k='v'>" + "<b/>".repeat(19) + "</r>"), outcome("<r>" + "<b/>".repeat(19) + "t</r>"),
			outcome("<r>" + "<b k='v'>t</b>".repeat(6) + "<b/></r>"), outcome("<r>" + "<b k='v'>t</b>".repeat(6) + "<b/><b/></r>"),
			// CDATA 和它前后的文本算同一段。
			outcome("<r>" + "<b/>".repeat(18) + "a<![CDATA[b]]>c</r>"),
			outcome(sized(1000)), outcome(sized(1001)),
			// 上限按字节数,不按字符数:334 个三字节的字就超了。
			outcome("<a>" + "纸".repeat(331) + "</a>"), outcome("<a>" + "纸".repeat(332) + "</a>"),
		];`}))
	wantList(t, h.value(h.search("x")),
		5, "RangeError: ctx.xml.parse: the document is nested too deeply",
		20, "RangeError: ctx.xml.parse: the document has too many nodes",
		"RangeError: ctx.xml.parse: the document has too many nodes", "RangeError: ctx.xml.parse: the document has too many nodes",
		8, "RangeError: ctx.xml.parse: the document has too many nodes",
		19,
		1, "RangeError: ctx.xml.parse: the document is larger than the limit",
		1, "RangeError: ctx.xml.parse: the document is larger than the limit")
}

// inflateBombOutcomes / hostileXMLOutcomes:脚本的前半段,把各次尝试的结局收进 outcomes。%q 处填 gzip 炸弹的 base64。
const inflateBombOutcomes = `const bomb = Uint8Array.from(atob(%q), (c) => c.charCodeAt(0));
		const outcomes = [];
		for (const options of [{ format: "gzip" }, { format: "gzip", maxBytes: 1e12 }, { format: "gzip", maxBytes: 9 << 20 }]) {
			try { outcomes.push((await ctx.zlib.inflate(bomb, options)).length); } catch (e) { outcomes.push(e.name); }
		}
`

const hostileXMLOutcomes = `const laughs = '<!DOCTYPE lolz [<!ENTITY lol "lol"><!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">' +
			'<!ENTITY lol3 "&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;&lol2;">]><lolz>&lol3;</lolz>';
		const outcomes = [];
		for (const text of [
			"<a>".repeat(100000) + "</a>".repeat(100000),
			"<r>" + "<b/>".repeat(1500000) + "</r>",
			laughs,
			'<!DOCTYPE a [<!ENTITY xxe SYSTEM "file:///etc/passwd">]><a>&xxe;</a>',
			"<a>" + "x".repeat(9 << 20) + "</a>",
		]) {
			try { ctx.xml.parse(text); outcomes.push("parsed"); } catch (e) { outcomes.push(e.name); }
		}
`

const (
	inflateBombRefused = "RangeError,RangeError,RangeError"
	hostileXMLRefused  = "RangeError,RangeError,SyntaxError,SyntaxError,RangeError"
)

// 压缩炸弹、恶意 XML 在产品的上限下各是什么结局。进程内、不设执行时间上限,结局不取决于机器快慢;真进程里的那两条
// 对抗用例(basics_process_test.go)用的是同一段脚本,看的是进程扛不扛得住。
func TestHostileInputsAreRefusedAtTheProductionLimits(t *testing.T) {
	t.Parallel()
	_, _, bomb := deflated(t, make([]byte, 64<<20))
	h := startInProcess(t, func(o *serverOptions) { o.limits.jsTimePerCall = time.Hour })
	h.ready(valuePlugin(map[string]string{
		"bomb": fmt.Sprintf(inflateBombOutcomes, bomb) + `return outcomes.join();`,
		"xml":  hostileXMLOutcomes + `return outcomes.join();`,
	}))
	wantValue(t, h.value(h.search("bomb")), any(inflateBombRefused))
	wantValue(t, h.value(h.search("xml")), any(hostileXMLRefused))
}

// 跑得久的原生函数每做完一块问一次「脚本是不是已经被打断」,是就当场收手。
func TestLongNativeHelpersStopOnceAborted(t *testing.T) {
	t.Parallel()
	// after(n):前 n 次问都答没有,之后答打断了;asked 是一共问了几次。
	after := func(n int) (aborted func() bool, asked *int) {
		calls := 0
		return func() bool { calls++; return calls > n }, &calls
	}
	big := bytes.Repeat([]byte{0xb0, 0xa1}, 4*textDecodeChunk)
	wide := make([]byte, 16*textDecodeChunk)
	for i := 0; i < len(wide); i += 2 {
		wide[i] = 'a'
	}
	gbk, err := simplifiedchinese.GB18030.NewDecoder().Bytes(big)
	if err != nil || len(gbk) != len(big)/2*3 {
		t.Fatal(err, len(gbk))
	}
	cases := map[string]func(aborted func() bool) bool{
		"decodeText gbk": func(aborted func() bool) bool {
			text, ok := decodeText(encodingGBK, big, false, false, aborted)
			return ok && text == string(gbk)
		},
		"decodeText utf-16le": func(aborted func() bool) bool {
			text, ok := decodeText(encodingUTF16LE, wide, false, false, aborted)
			return ok && len(text) == len(wide)/2
		},
		"writeChunked": func(aborted func() bool) bool {
			return writeChunked(newHash("SHA-256")(), make([]byte, 8*cryptoChunk), aborted)
		},
		"aesCBC": func(aborted func() bool) bool {
			_, failure := aesCBC(true, make([]byte, 16), make([]byte, 16), make([]byte, 8*cryptoChunk), aborted)
			return failure == ""
		},
		"aesCTR": func(aborted func() bool) bool {
			_, failure := aesCTR(make([]byte, 16), make([]byte, 16), 64, make([]byte, 8*cryptoChunk), aborted)
			return failure == ""
		},
		"inflate": func(aborted func() bool) bool {
			var packed bytes.Buffer
			w := gzip.NewWriter(&packed)
			w.Write(make([]byte, 8*inflateChunk))
			w.Close()
			out, failure := inflate("gzip", packed.Bytes(), 1<<30, aborted)
			return failure == "" && len(out) == 8*inflateChunk
		},
		"parseXML": func(aborted func() bool) bool {
			lim := productionLimits
			lim.maxXMLNodes = 1 << 30
			root, failure := parseXML("<a>"+strings.Repeat("<b/>", 4*xmlAbortEvery)+"</a>", lim, aborted)
			return failure == nil && len(root.children) == 4*xmlAbortEvery
		},
	}
	for name, run := range cases {
		never, asked := after(1 << 30)
		if !run(never) || *asked < 4 {
			t.Errorf("%s: 没被打断时该做完,而且中途问过几次(问了 %d 次)", name, *asked)
		}
		soon, asked := after(2)
		if run(soon) || *asked != 3 {
			t.Errorf("%s: 第 3 次问到被打断就该收手(问了 %d 次)", name, *asked)
		}
	}
}

// 原生函数问的就是事件循环的那个「这一段脚本被打断过没有」:解析一份八百万个元素的文档要将近一秒,中途被打断它就
// 收手,调用按取消应答、进程留着;要是它不理会,就会拖过「打断之后还不停」的硬线、进程退出。
//
// 打断由引擎的取消来发,而且等脚本报了「文档拼好了」才发:拼文档、摊平是打不断的,机器忙的时候它们自己就能拖过那条
// 硬线,不能算进去。脚本报完一步不停地进解析,取消的宽限期(1 毫秒)一过 Interrupt 就落在解析里。
//
// 那条硬线是墙上时钟,有两种情形这一遍下不了结论,跳过:进程退出了、而 stallWatch 量到整个测试进程被晾过硬线的三分之一
// 以上(原生函数再守规矩也赶不上);取消还没发到、解析已经做完了(测试这一头被晾了一秒)。收手这件事本身另有不看时钟的
// 用例守着(TestLongNativeHelpersStopOnceAborted、TestLongNativeHelpersAreWiredToTheInterrupt、
// TestRunStateInterruptPending)。
func TestLongNativeHelperYieldsToTheInterrupt(t *testing.T) {
	t.Parallel()
	const hardKill = 300 * time.Millisecond
	longestStall := stallWatch(t)
	h := startInProcess(t, func(o *serverOptions) {
		o.limits.jsTimePerCall, o.limits.cancelGrace, o.limits.interruptHardKill = time.Hour, time.Millisecond, hardKill
		o.limits.maxXMLBytes, o.limits.maxXMLNodes = 64<<20, 1<<30
	})
	h.ready(valuePlugin(map[string]string{
		"x": `const text = "<a>" + "<b/>".repeat(8000000) + "</a>";
			text.charCodeAt(text.length - 1);
			ctx.log("built");
			return ctx.xml.parse(text).documentElement.children.length;`,
		"after": `return "alive";`,
	}))
	id := h.search("x")
	h.hostRequest("host/log")
	h.notify("$/cancelRequest", message{"id": id})
	cancelled := time.Now()
	// 进程内的「退出」只是记一笔:事件循环还卡在原生函数里时输出不会关,所以两头一起等。
	var response message
	for response == nil {
		var line []byte
		select {
		case line = <-h.lines:
		case exit := <-h.exited:
			if stall := longestStall(); stall >= hardKill/3 {
				t.Skipf("the test process itself was stalled for %v; a %v hard limit cannot be judged on a machine this busy", stall.Round(time.Millisecond), hardKill)
			}
			t.Fatalf("the host exited with code %d %v after the call was cancelled (longest stall of the test process: %v); stderr: %s",
				exit, time.Since(cancelled).Round(time.Millisecond), longestStall().Round(time.Millisecond), h.stderr.String())
		case <-time.After(testWait):
			h.fatalf("neither an answer nor an exit within %v", testWait)
		}
		var msg message
		if err := json.Unmarshal(line, &msg); err != nil {
			t.Fatalf("not JSON: %s", line)
		}
		if _, isRequest := msg["method"]; !isRequest && idOf(msg) == id {
			response = msg
		}
	}
	failed, isFailure := response["error"].(message)
	if !isFailure {
		t.Skipf("the document was parsed before the cancellation got through (longest stall of the test process: %v)", longestStall().Round(time.Millisecond))
	}
	if code, _ := failed["code"].(float64); int(code) != codeCancelled {
		t.Fatalf("got %v", response)
	}
	wantValue(t, h.value(h.search("after")), any("alive"))
}

// stallWatch 量这个测试进程被晾了多久:一个 goroutine 每 5 毫秒醒一次,记下相邻两次醒来最长隔了多久。返回的函数读这个值。
func stallWatch(t *testing.T) func() time.Duration {
	t.Helper()
	const beat = 5 * time.Millisecond
	var longest atomic.Int64
	stop := make(chan struct{})
	done := make(chan struct{})
	go func() {
		defer close(done)
		ticker := time.NewTicker(beat)
		defer ticker.Stop()
		last := time.Now()
		for {
			select {
			case <-stop:
				return
			case <-ticker.C:
			}
			now := time.Now()
			if gap := int64(now.Sub(last) - beat); gap > longest.Load() {
				longest.Store(gap)
			}
			last = now
		}
	}()
	t.Cleanup(func() {
		close(stop)
		<-done
	})
	return func() time.Duration { return time.Duration(longest.Load()) }
}

// 四组原生函数拿到的都是事件循环的 interruptPending,不是一个永远答「没有」的函数。
func TestLongNativeHelpersAreWiredToTheInterrupt(t *testing.T) {
	t.Parallel()
	source, err := os.ReadFile("runtime.go")
	if err != nil {
		t.Fatal(err)
	}
	for _, install := range []string{
		"installTextNatives(vm, native, h.run.interruptPending)",
		"installCryptoNatives(vm, native, h.s.lim, h.run.interruptPending)",
		"installInflateNative(vm, native, h.s.lim, h.run.interruptPending)",
		"installXMLNative(vm, native, h.s.lim, h.run.interruptPending)",
	} {
		if !strings.Contains(string(source), install) {
			t.Errorf("runtime.go 里没有 %s", install)
		}
	}
}

func TestRunStateInterruptPending(t *testing.T) {
	t.Parallel()
	var r runState
	if r.interruptPending() {
		t.Fatal("没有脚本在跑时不算被打断")
	}
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `return 1;`}))
	h.value(h.search("x"))
	owner := &call{}
	gen := r.begin(owner, h.server.js.vm)
	if r.interruptPending() {
		t.Fatal("刚开始跑、没人打断")
	}
	if !r.interrupt(tokenJSTime, func(running uint64, _ *call) bool { return running == gen }, func(uint64) {}) || !r.interruptPending() {
		t.Fatal("发过 Interrupt 之后该答被打断了")
	}
	r.end()
	if r.interruptPending() {
		t.Fatal("这一段跑完之后不算")
	}
}

// 运行中作废 runtime(内部错误、内存超限)一律经 discardRuntime:同一个 runtime 里别的在途调用当场应答,不等截止定时器。
// 内存超限那一路的行为由 TestMemorySoftLimitDiscardsTheRuntimeAndTheNextCallRebuildsIt 覆盖;内部错误造不出来,这里钉住两处都走它。
func TestRuntimeDiscardAnswersEveryActiveCall(t *testing.T) {
	t.Parallel()
	source, err := os.ReadFile("runtime.go")
	if err != nil {
		t.Fatal(err)
	}
	for _, fn := range []string{"func (h *jsHost) settle(", "func (h *jsHost) checkMemory("} {
		start := strings.Index(string(source), fn)
		if start < 0 {
			t.Fatalf("runtime.go 里没有 %s", fn)
		}
		body := string(source[start:])
		body = body[:strings.Index(body, "\n}\n")]
		if !strings.Contains(body, "h.discardRuntime(") || strings.Contains(body, "h.dropRuntime()") {
			t.Errorf("%s 作废 runtime 应经 discardRuntime、不直接 dropRuntime", fn)
		}
	}
}
