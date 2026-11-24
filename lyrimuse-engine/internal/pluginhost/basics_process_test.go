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
//
// 这几条的脚本空闲时用不了执行时间上限的三成,但那是墙上时钟:机器忙到脚本在上限之内跑不完时,它是被执行时间上限打断的
// (finished 返回 false)。这也是拦下了:接着照样核进程扛住了、还能用,只是这一遍看不到脚本本来要交的结果。那些结果由
// TestHostileInputsAreRefusedAtTheProductionLimits 在进程内、不设执行时间上限地钉着。见 09 章决策 416。

// finished 等这次攻击的应答:脚本跑完了,返回它交回来的那条的 id;被执行时间上限打断了(-32802 jsTime),返回 false。
// 别的错误都是用例失败。
func (a *adversary) finished(t *testing.T) (string, bool) {
	t.Helper()
	msg := a.host.response(a.id)
	if _, failed := msg["error"]; failed {
		if code, limit := errorOf(msg); code != codeResourceExhausted || limit != "jsTime" {
			a.host.fatalf("request %d failed: %v", a.id, msg["error"])
		}
		t.Logf("机器太忙:脚本 %v 还没跑完,被执行时间上限打断", a.elapsed().Round(time.Millisecond))
		return "", false
	}
	result, _ := msg["result"].(message)
	id, _ := result["items"].([]any)[0].(message)["id"].(string)
	return id, true
}

// 压缩炸弹:几十 KB 的 gzip 解出来是 64 MB。解到上限(8 MB)就停,Promise 以 RangeError 结束;脚本把 maxBytes 写得再大
// 也抬不高这条线。进程占的内存没有跟着涨,照常可用。
func TestAdversarialInflateBombIsRefused(t *testing.T) {
	t.Parallel()
	_, _, bomb := deflated(t, make([]byte, 64<<20))
	a := attack(t, fmt.Sprintf(inflateBombOutcomes, bomb)+`return [{ id: outcomes.join(), title: "t", artist: "" }];`)
	outcomes, finished := a.finished(t)
	if finished {
		wantValue(t, outcomes, inflateBombRefused)
	}
	footprint, err := seatbelt.Footprint(a.host.pid)
	if err != nil || footprint > 100<<20 {
		t.Fatalf("footprint is %d MB after refusing the bomb (%v)", footprint>>20, err)
	}
	if finished {
		t.Logf("压缩炸弹(%d KB 的 gzip,解出来 64 MB):%v 后三次都以 RangeError 结束,footprint %d MB,进程继续可用",
			len(bomb)*3/4>>10, a.elapsed().Round(time.Millisecond), footprint>>20)
	}
	wantValue(t, a.survived(t), "2")
}

// 恶意的 XML:十万层嵌套、一百五十万个元素、层层展开的内部实体(billion laughs)、指向本机文件的外部实体、超过大小
// 上限的文档。前两种和最后一种到了上限就是 RangeError,实体那两种是解析错误(DTD 整段不认);都很快,进程继续可用。
func TestAdversarialHostileXMLIsRefused(t *testing.T) {
	t.Parallel()
	a := attack(t, hostileXMLOutcomes+`return [{ id: outcomes.join(), title: "t", artist: "" }];`)
	if outcomes, finished := a.finished(t); finished {
		wantValue(t, outcomes, hostileXMLRefused)
		t.Logf("恶意 XML 五种:%v 后全部被拒,进程继续可用", a.elapsed().Round(time.Millisecond))
	}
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
	if digest, finished := a.finished(t); finished {
		wantValue(t, digest, hex.EncodeToString(sum[:]))
		t.Logf("96 MB 的摘要输入:%v 后算完,进程继续可用", a.elapsed().Round(time.Millisecond))
	}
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
