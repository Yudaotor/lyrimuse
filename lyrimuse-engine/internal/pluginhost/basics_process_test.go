//go:build darwin

package pluginhost

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"testing"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/seatbelt"
)

// 宿主基础件的对抗用例:真的 plugin-host 进程、产品的上限。

// 压缩炸弹:几十 KB 的 gzip 解出来是 64 MB。解到上限(8 MB)就停,Promise 以 RangeError 结束;脚本把 maxBytes 写得再大
// 也抬不高这条线。进程占的内存没有跟着涨,照常可用。
func TestAdversarialInflateBombIsRefused(t *testing.T) {
	t.Parallel()
	_, _, bomb := deflated(t, make([]byte, 64<<20))
	a := attack(t, fmt.Sprintf(`const bomb = Uint8Array.from(atob(%q), (c) => c.charCodeAt(0));
		const outcomes = [];
		for (const options of [{ format: "gzip" }, { format: "gzip", maxBytes: 1e12 }, { format: "gzip", maxBytes: 9 << 20 }]) {
			try { outcomes.push((await ctx.zlib.inflate(bomb, options)).length); } catch (e) { outcomes.push(e.name); }
		}
		return [{ id: outcomes.join(), title: "t", artist: "" }];`, bomb))
	result, _ := a.host.result(a.id).(message)
	wantValue(t, result["items"].([]any)[0].(message)["id"], any("RangeError,RangeError,RangeError"))
	footprint, err := seatbelt.Footprint(a.host.pid)
	if err != nil || footprint > 100<<20 {
		t.Fatalf("footprint is %d MB after refusing the bomb (%v)", footprint>>20, err)
	}
	t.Logf("压缩炸弹(%d KB 的 gzip,解出来 64 MB):%v 后三次都以 RangeError 结束,footprint %d MB,进程继续可用",
		len(bomb)*3/4>>10, a.elapsed().Round(time.Millisecond), footprint>>20)
	wantValue(t, a.survived(t), "2")
}

// 恶意的 XML:十万层嵌套、一百五十万个元素、层层展开的内部实体(billion laughs)、指向本机文件的外部实体、超过大小
// 上限的文档。前两种和最后一种到了上限就是 RangeError,实体那两种是解析错误(DTD 整段不认);都很快,进程继续可用。
func TestAdversarialHostileXMLIsRefused(t *testing.T) {
	t.Parallel()
	a := attack(t, `const laughs = '<!DOCTYPE lolz [<!ENTITY lol "lol"><!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">' +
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
		return [{ id: outcomes.join(), title: "t", artist: "" }];`)
	result, _ := a.host.result(a.id).(message)
	wantValue(t, result["items"].([]any)[0].(message)["id"], any("RangeError,RangeError,SyntaxError,SyntaxError,RangeError"))
	t.Logf("恶意 XML 五种:%v 后全部被拒,进程继续可用", a.elapsed().Round(time.Millisecond))
	wantValue(t, a.survived(t), "2")
}

// 很大的摘要输入:96 MB 照算(摘要不复制输入、不另占内存),结果对;输入大到越过内存线的,分配那一下就被堆看门狗拦住,
// 拿不到结果。后一种脚本算完拿着那块内存等一个永远不结束的 Promise,结局不取决于看门狗哪一次轮询赶上。
func TestAdversarialHugeDigestInput(t *testing.T) {
	t.Parallel()
	sum := sha256.Sum256(make([]byte, 96<<20))
	a := attack(t, `const big = new Uint8Array(96 << 20);
		const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", big));
		return [{ id: Array.from(digest).map((b) => b.toString(16).padStart(2, "0")).join(""), title: "t", artist: "" }];`)
	result, _ := a.host.result(a.id).(message)
	wantValue(t, result["items"].([]any)[0].(message)["id"], any(hex.EncodeToString(sum[:])))
	t.Logf("96 MB 的摘要输入:%v 后算完,进程继续可用", a.elapsed().Round(time.Millisecond))
	wantValue(t, a.survived(t), "2")

	b := attack(t, `const big = new Uint8Array(400 << 20);
		const digest = await crypto.subtle.digest("SHA-256", big);
		await new Promise(() => {});
		return [{ id: String(big.length + digest.byteLength), title: "t", artist: "" }];`)
	response, exit := b.outcome(t)
	if response != nil {
		if code, limit := errorOf(response); code != codeResourceExhausted || limit != "memory" {
			t.Fatalf("got %v", response)
		}
	} else if exit != exitMemory {
		t.Fatalf("exit code %d; stderr: %s", exit, b.host.stderr.String())
	}
	t.Logf("400 MB 的摘要输入:%v 后被内存线拦住(应答 %v,退出码 %d)", b.elapsed().Round(time.Millisecond), response != nil, exit)
}
