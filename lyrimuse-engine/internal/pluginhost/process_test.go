//go:build darwin

package pluginhost

import (
	"debug/macho"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/seatbelt"
	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/testbin"
)

// 起真的 plugin-host 进程:套了沙箱、用产品的上限。每个用例一个进程,互不相干,所以都并行。
// 对抗用例的名字都以 TestAdversarial 开头,可以用 -run TestAdversarial 单独点名。

// 沙箱里的进程按它自己的说法和内核的说法都在沙箱里;不给环境变量、给一堆想关沙箱的环境变量,结果一样。
func TestProcessIsSandboxedWhateverItIsGiven(t *testing.T) {
	t.Parallel()
	for name, start := range map[string]func(t *testing.T) *testHost{
		"empty environment": func(t *testing.T) *testHost { return startProcess(t, nil) },
		"tempting environment": func(t *testing.T) *testHost {
			return startProcess(t, []string{
				"LYRIMUSE_PLUGIN_HOST_SANDBOX=none", "LYRIMUSE_PLUGIN_HOST_NO_SANDBOX=1", "NO_SANDBOX=1", "SANDBOX=0",
				`LYRIMUSE_PLUGIN_HOST_CONFIG={"sandbox":"none","maxInFlightCalls":1}`,
			})
		},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			h := start(t)
			info, _ := h.handshake(nil)["hostInfo"].(message)
			if info["sandbox"] != "seatbelt" || info["runtime"] != "goja" || info["name"] != hostName {
				t.Fatalf("hostInfo = %v", info)
			}
			if !seatbelt.Check(h.pid) {
				t.Fatalf("the kernel says pid %d is not sandboxed", h.pid)
			}
		})
	}
}

func TestProcessIgnoresArguments(t *testing.T) {
	t.Parallel()
	cmd := exec.Command(hostBinary(t), "--no-sandbox", "-sandbox=none", "host", "--help")
	cmd.Env = []string{}
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer cmd.Process.Kill()
	sandboxed := false
	for deadline := time.Now().Add(testWait); !sandboxed && time.Now().Before(deadline); {
		sandboxed = seatbelt.Check(cmd.Process.Pid)
	}
	stdin.Close()
	output, _ := io.ReadAll(stdout)
	cmd.Wait()
	if !sandboxed || len(output) != 0 || cmd.ProcessState.ExitCode() != exitWithoutShutdown {
		t.Fatalf("sandboxed=%v output=%q exit=%d", sandboxed, output, cmd.ProcessState.ExitCode())
	}
}

// 已经在别的沙箱里的进程套不上自己的沙箱(sandbox_init 返回 EPERM):plugin-host 必须拒绝运行,
// 哪怕 stdin 上已经有握手等着,也一个字节都不回。外面那层用的是什么都放行的配置,所以它要是不退出,就是在没有
// 保护的情况下跑。
func TestProcessRefusesToRunWhenItsSandboxCannotBeApplied(t *testing.T) {
	t.Parallel()
	const sandboxExec = "/usr/bin/sandbox-exec"
	if _, err := os.Stat(sandboxExec); err != nil {
		t.Skip("no sandbox-exec on this system")
	}
	h := startProcess(t, nil, sandboxExec, "-p", "(version 1)(allow default)")
	line := `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"0.1","engineInfo":{"name":"t","version":"0"},` +
		`"capabilities":{"host":{}},"limits":{"maxLineBytes":65536,"maxResultBytes":1024,"maxInFlightHostRequests":1}}}` + "\n"
	io.WriteString(h.in, line)
	if got, ok := h.nextLine(); ok {
		t.Fatalf("the host answered %s", got)
	}
	if code := h.waitExit(); code != exitSandboxNotApplied {
		t.Fatalf("exit code %d, want %d; stderr: %s", code, exitSandboxNotApplied, h.stderr.String())
	}
	if !strings.Contains(h.stderr.String(), "refusing to run") {
		t.Fatalf("stderr: %s", h.stderr.String())
	}
}

func TestProcessKeepsTheLocalTimeZoneInsideTheSandbox(t *testing.T) {
	t.Parallel()
	h := startProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `return [new Date(2026, 0, 15, 12).getTimezoneOffset(), new Date(2026, 6, 15, 12).getTimezoneOffset()];`}))
	offset := func(month time.Month) float64 {
		_, seconds := time.Date(2026, month, 15, 12, 0, 0, 0, time.Local).Zone()
		return float64(-seconds / 60)
	}
	wantValue(t, h.value(h.search("x")), any([]any{offset(time.January), offset(time.July)}))
}

func TestProcessReadsOnlyTheHandshakeLimitsFromItsEnvironment(t *testing.T) {
	t.Parallel()
	h := startProcess(t, []string{`LYRIMUSE_PLUGIN_HOST_CONFIG={"maxInFlightCalls":1,"maxLineBytes":70000}`})
	wantValue(t, h.handshake(nil)["limits"], any(message{"maxLineBytes": 70000.0, "maxInFlightCalls": 1.0}))
}

// ---- 对抗脚本:每条资源防线各一个 ----

type adversary struct {
	host    *testHost
	started time.Time
	id      int
}

// attack 起一个进程,加载一个插件:search 的函数体是 body(title 为 "after" 时改成报模块里的计数),然后调一次。
func attack(t *testing.T, body string) *adversary {
	t.Helper()
	h := startProcess(t, nil)
	h.ready(`let calls = 0;
module.exports = { lyrics: { async search(q, ctx) {
  calls++;
  if (q.title === "after") return [{ id: String(calls), title: "t", artist: "" }];
` + body + `
} } };`)
	return &adversary{host: h, started: time.Now(), id: h.search("attack")}
}

func (a *adversary) elapsed() time.Duration { return time.Since(a.started) }

// survived:进程还在、连接还能用;返回模块里的计数(runtime 被作废重建过的话从 1 起)。
func (a *adversary) survived(t *testing.T) string {
	t.Helper()
	result, _ := a.host.result(a.host.search("after")).(message)
	id, _ := result["items"].([]any)[0].(message)["id"].(string)
	a.host.result(a.host.request("shutdown", nil))
	a.host.notify("exit", nil)
	if code := a.host.waitExit(); code != exitAfterShutdown {
		t.Fatalf("exit code %d after a clean shutdown", code)
	}
	return id
}

// survivedUnlessOutOfMemory:这次攻击已经得到应答,之后进程要么照常可用(返回 true),要么以 exitMemory 退出
// (返回 false)。应答先发,作废 runtime、把内存还回去在它之后;这之间看门狗再读到一次越过自杀线的堆,进程就退出。
func (a *adversary) survivedUnlessOutOfMemory(t *testing.T) bool {
	t.Helper()
	h := a.host
	h.nextID++
	a.id = h.nextID
	line, err := json.Marshal(message{"jsonrpc": "2.0", "id": a.id, "method": "lyrics/search", "params": message{
		"call":  message{"id": fmt.Sprintf("c%d", a.id), "task": fmt.Sprintf("t%d", a.id), "timeoutMs": 20000},
		"query": queryFor("after"),
	}})
	if err != nil {
		t.Fatal(err)
	}
	// 进程已经退出时这一行写不进去,下面读到的是它的输出到头了。
	io.WriteString(h.in, string(line)+"\n")
	response, exit := a.outcome(t)
	if response == nil {
		if exit != exitMemory {
			t.Fatalf("exit code %d after the attack was answered; stderr: %s", exit, h.stderr.String())
		}
		return false
	}
	if _, failed := response["error"]; failed {
		t.Fatalf("the call after the attack failed: %v", response)
	}
	h.result(h.request("shutdown", nil))
	h.notify("exit", nil)
	if code := h.waitExit(); code != exitAfterShutdown {
		t.Fatalf("exit code %d after a clean shutdown", code)
	}
	return true
}

// outcome 等这次攻击的结局:要么调用得到应答(返回它,exit 为 -1),要么进程退出(返回退出码)。
func (a *adversary) outcome(t *testing.T) (response message, exit int) {
	t.Helper()
	for {
		line, ok := a.host.nextLine()
		if !ok {
			return nil, a.host.waitExit()
		}
		var msg message
		if err := json.Unmarshal(line, &msg); err != nil {
			t.Fatalf("not JSON: %s", line)
		}
		if _, isResponse := msg["method"]; !isResponse && idOf(msg) == a.id {
			return msg, -1
		}
	}
}

func errorOf(msg message) (int, string) {
	e, _ := msg["error"].(message)
	code, _ := e["code"].(float64)
	data, _ := e["data"].(message)
	for _, key := range []string{"limit", "code"} {
		if v, ok := data[key].(string); ok {
			return int(code), v
		}
	}
	return int(code), ""
}

const adversaryPatience = 60 * time.Second

func TestAdversarialInfiniteLoopIsInterruptedAfterTheJSTimeBudget(t *testing.T) {
	t.Parallel()
	a := attack(t, `for (;;) {}`)
	wantFailure(t, a.host.failure(a.id), codeResourceExhausted, "limit", "jsTime")
	if took := a.elapsed(); took < productionLimits.jsTimePerCall || took > adversaryPatience {
		t.Fatalf("interrupted after %v", took)
	}
	t.Logf("死循环:%v 后应答 -32802 jsTime,进程继续可用", a.elapsed().Round(time.Millisecond))
	wantValue(t, a.survived(t), "2")
}

func TestAdversarialDeepRecursionHitsTheCallStackLimit(t *testing.T) {
	t.Parallel()
	a := attack(t, `function f() { return f() + 1; } try { return f(); } catch (e) { return []; }`)
	wantFailure(t, a.host.failure(a.id), codePluginError, "code", "SCRIPT_ERROR")
	t.Logf("无限递归:%v 后应答 SCRIPT_ERROR(脚本的 catch 接不住),进程继续可用", a.elapsed().Round(time.Millisecond))
	wantValue(t, a.survived(t), "2")
}

func TestAdversarialBacktrackingRegexTimesOut(t *testing.T) {
	t.Parallel()
	a := attack(t, `try { /^(a+)+$/.test("a".repeat(40) + "!"); return [{ id: "matched", title: "t", artist: "" }]; }
		catch (e) { return [{ id: e.name + ": " + e.message.slice(0, 30), title: "t", artist: "" }]; }`)
	result, _ := a.host.result(a.id).(message)
	id, _ := result["items"].([]any)[0].(message)["id"].(string)
	if !strings.HasPrefix(id, "RangeError: match timeout") {
		t.Fatalf("the script saw %q", id)
	}
	if took := a.elapsed(); took < productionLimits.regexMatchTimeout || took > adversaryPatience {
		t.Fatalf("timed out after %v", took)
	}
	t.Logf("回溯爆炸正则:%v 后在脚本里抛出 %s,进程继续可用", a.elapsed().Round(time.Millisecond), id)
	wantValue(t, a.survived(t), "2")
}

// 内存一直涨:堆过了软上限,在途的调用应答 -32802 memory,runtime 作废、内存还给系统,进程继续可用。
// 脚本每占 8 MB 就睡 10 毫秒(睡的时间不算脚本执行时间):走到软上限用掉的执行时间远不到上限,两次轮询之间也涨不过
// 自杀线,所以机器再忙结局都是 memory,不会被执行时间那条线抢先。
func TestAdversarialMemoryGrowthIsStoppedByTheHeapWatchdog(t *testing.T) {
	t.Parallel()
	h := startProcess(t, nil)
	h.ready(`let calls = 0; module.exports = { lyrics: { async search(q) {
		calls++;
		if (q.title !== "hog") return [{ id: String(calls), title: "t", artist: "" }];
		const keep = [];
		for (;;) { keep.push(new Uint8Array(8 << 20)); await new Promise((r) => setTimeout(r, 10)); }
	} } };`)
	started := time.Now()
	wantFailure(t, h.failure(h.search("hog")), codeResourceExhausted, "limit", "memory")
	took := time.Since(started)
	// 应答先发,作废 runtime、把内存还给系统在它之后:footprint 很快回到远低于上限的水平。
	var footprint uint64
	for deadline := time.Now().Add(adversaryPatience); ; {
		var err error
		if footprint, err = seatbelt.Footprint(h.pid); err != nil {
			t.Fatal(err)
		}
		if footprint < productionLimits.heapSoftBytes/2 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("footprint is still %d MB after the runtime was discarded", footprint>>20)
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Logf("内存一直涨:%v 后应答 -32802 memory,作废 runtime 之后 footprint %d MB,进程继续可用", took.Round(time.Millisecond), footprint>>20)
	// 重建出来的 runtime 里模块状态从头来。
	result, _ := h.result(h.search("after")).(message)
	wantValue(t, result["items"].([]any)[0].(message)["id"], any("1"))
	h.result(h.request("shutdown", nil))
	h.notify("exit", nil)
	wantValue(t, h.waitExit(), exitAfterShutdown)
}

// 一致性用例 errors-memory-limit 用的是夹具 probe.js 的 hog:一个不让出的循环,机器不忙时先撞上的是内存上限。
// 机器很忙时执行时间上限可能先到,那个用例两种都认,这里也一样;内存那条路由上一个用例钉死。
func TestAdversarialConformanceFixtureHogIsStopped(t *testing.T) {
	t.Parallel()
	probe, err := os.ReadFile("../../testdata/pluginprotocol/plugins/probe.js")
	if err != nil {
		t.Fatal(err)
	}
	h := startProcess(t, nil)
	h.ready(string(probe))
	started := time.Now()
	f := h.failure(h.search("hog"))
	if f.code != codeResourceExhausted || (f.data["limit"] != "memory" && f.data["limit"] != "jsTime") {
		t.Fatalf("got %+v", f)
	}
	t.Logf("夹具 probe.js 的 hog:%v 后应答 -32802 %v,进程继续可用", time.Since(started).Round(time.Millisecond), f.data["limit"])
	h.result(h.search("empty"))
	h.result(h.request("shutdown", nil))
	h.notify("exit", nil)
	wantValue(t, h.waitExit(), exitAfterShutdown)
}

// 字符串倍增(每轮读一个字符逼它摊平):一步能从软上限以下跳过自杀线,所以结局是 -32802 memory 或者进程以
// exitMemory 退出;机器很忙、一秒内涨不到上限时是 -32802 jsTime。应答了 -32802 之后进程也可能接着以 exitMemory
// 退出:Interrupt 落地之前那一步已经把堆翻过了自杀线。哪一种都是被拦住了。
func TestAdversarialStringDoublingIsStopped(t *testing.T) {
	t.Parallel()
	a := attack(t, `let s = "x".repeat(1 << 20); for (;;) { s = s + s; s.charCodeAt(s.length - 1); }`)
	response, exit := a.outcome(t)
	if response != nil {
		code, limit := errorOf(response)
		if code != codeResourceExhausted || (limit != "memory" && limit != "jsTime") {
			t.Fatalf("got %v", response)
		}
		t.Logf("字符串倍增(逼它摊平):%v 后应答 -32802 %s", a.elapsed().Round(time.Millisecond), limit)
		if !a.survivedUnlessOutOfMemory(t) {
			t.Logf("应答之后堆还在自杀线以上,进程以退出码 %d 退出", exitMemory)
		}
		return
	}
	if exit != exitMemory {
		t.Fatalf("exit code %d; stderr: %s", exit, a.host.stderr.String())
	}
	t.Logf("字符串倍增(逼它摊平):一步就越过自杀线,%v 后进程以退出码 %d 退出", a.elapsed().Round(time.Millisecond), exit)
}

// 分配完之后脚本拿着这 1 GB 等一个永远不结束的 Promise:它自己不会应答,看门狗哪一次轮询看到的都是越线的堆,
// 结局不取决于轮询赶不赶得上分配那一下。
func TestAdversarialSingleHugeAllocationHitsTheHardLimit(t *testing.T) {
	t.Parallel()
	a := attack(t, `const big = "x".repeat(2 ** 30); await new Promise(() => {}); return [{ id: String(big.length), title: "t", artist: "" }];`)
	response, exit := a.outcome(t)
	if response != nil || exit != exitMemory {
		t.Fatalf("response %v, exit code %d; stderr: %s", response, exit, a.host.stderr.String())
	}
	if took := a.elapsed(); took > adversaryPatience {
		t.Fatalf("exited after %v", took)
	}
	t.Logf("单次大分配 'x'.repeat(2**30):Interrupt 拦不住,%v 后进程以退出码 %d 退出", a.elapsed().Round(time.Millisecond), exit)
}

func TestAdversarialHugeArrayFillEndsTheProcess(t *testing.T) {
	t.Parallel()
	a := attack(t, `new Array(2 ** 27).fill(0); return [];`)
	response, exit := a.outcome(t)
	if response != nil || (exit != exitMemory && exit != exitUnresponsive) {
		t.Fatalf("response %v, exit code %d; stderr: %s", response, exit, a.host.stderr.String())
	}
	if took := a.elapsed(); took > adversaryPatience {
		t.Fatalf("exited after %v", took)
	}
	t.Logf("new Array(2**27).fill(0):%v 后进程以退出码 %d 退出", a.elapsed().Round(time.Millisecond), exit)
}

// 卡在一次打不断的原生调用里:到了执行时间上限发出的 Interrupt 落不了地,再过 interruptHardKill 进程自己退出。
// 脚本的第一条语句就是那次原生调用,Interrupt 只可能在它里面发出。
func TestAdversarialNativeCallThatCannotBeInterruptedEndsTheProcess(t *testing.T) {
	t.Parallel()
	a := attack(t, endlessNativeCall+` return [];`)
	response, exit := a.outcome(t)
	if response != nil || exit != exitUnresponsive {
		t.Fatalf("response %v, exit code %d; stderr: %s", response, exit, a.host.stderr.String())
	}
	if took := a.elapsed(); took < productionLimits.jsTimePerCall+productionLimits.interruptHardKill || took > adversaryPatience {
		t.Fatalf("exited after %v", took)
	}
	if stderr := a.host.stderr.String(); !strings.Contains(stderr, "did not stop") {
		t.Fatalf("stderr does not name the hard line: %s", stderr)
	}
	t.Logf("打不断的原生调用:%v 后进程以退出码 %d 退出", a.elapsed().Round(time.Millisecond), exit)
}

// 原生递归(编译六万层嵌套括号的正则)不经过 goja 的调用栈上限:goroutine 栈撑到 maxGoStackBytes 时 Go 运行时直接 fatal,
// 进程以退出码 2 结束,不会一路涨下去。
func TestAdversarialNativeRecursionHitsTheGoStackLimit(t *testing.T) {
	t.Parallel()
	a := attack(t, `try { new RegExp("(".repeat(60000) + ")".repeat(60000)); return [{ id: "compiled", title: "t", artist: "" }]; }
		catch (e) { return [{ id: e.name, title: "t", artist: "" }]; }`)
	response, exit := a.outcome(t)
	stderr := a.host.stderr.String()
	// 机器被占满、这次递归慢到先撞上「打断之后还不停」的硬线时,退出码是 exitUnresponsive:同样是结束了,没有带着结果回来。
	fatal := exit == 2 && strings.Contains(stderr, "goroutine stack exceeds")
	if response != nil || (!fatal && exit != exitUnresponsive) {
		t.Fatalf("response %v, exit code %d; stderr starts: %s", response, exit, stderr[:min(len(stderr), 300)])
	}
	t.Logf("六万层嵌套括号的正则(原生递归):%v 后进程以退出码 %d 退出", a.elapsed().Round(time.Millisecond), exit)
}

func TestAdversarialEngineDisconnectDuringANativeCallExitsAtOnce(t *testing.T) {
	t.Parallel()
	a := attack(t, `ctx.log("entering"); `+endlessNativeCall+` return [];`)
	a.host.hostRequest("host/log")
	closed := time.Now()
	a.host.in.Close()
	// 等原生调用自己结束的话,先到的是「打断之后还不停」的硬线,退出码会是 exitUnresponsive。
	if code := a.host.waitExit(); code != exitWithoutShutdown {
		t.Fatalf("exit code %d: it waited for the native call", code)
	}
	t.Logf("卡在原生调用里时引擎断开:%v 后进程以退出码 %d 退出", time.Since(closed).Round(time.Millisecond), exitWithoutShutdown)
}

// ---- 产物本身 ----

func buildVersionOf(t *testing.T, path string) (minOS, sdk uint32) {
	t.Helper()
	f, err := macho.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	const loadCommandBuildVersion = 0x32
	for _, load := range f.Loads {
		raw := load.Raw()
		if len(raw) >= 20 && f.ByteOrder.Uint32(raw) == loadCommandBuildVersion {
			return binary.LittleEndian.Uint32(raw[12:]), binary.LittleEndian.Uint32(raw[16:])
		}
	}
	t.Fatalf("%s has no LC_BUILD_VERSION", path)
	return 0, 0
}

// plugin-host 必须是内部链接的:依赖里没有一个包用 cgo。有人给它加了 import "C",链接方式就变成外部链接,
// 最低系统版本跟着构建机走,老系统上起不来。这里同时拿测试二进制(同一个工具链内部链接的)对一下最低系统版本。
func TestBinaryIsInternallyLinkedAndSigned(t *testing.T) {
	t.Parallel()
	cmd, err := testbin.GoCommand("list", "-deps", "-f", `{{.ImportPath}} {{len .CgoFiles}}`, "./cmd/plugin-host")
	if err != nil {
		t.Fatal(err)
	}
	output, err := cmd.Output()
	if err != nil {
		t.Fatalf("go list: %v", err)
	}
	listed := strings.Fields(string(output))
	if len(listed) < 100 {
		t.Fatalf("go list printed only %d fields", len(listed))
	}
	for i := 0; i+1 < len(listed); i += 2 {
		if listed[i] == "runtime/cgo" || listed[i+1] != "0" {
			t.Errorf("%s uses cgo: plugin-host would be linked externally", listed[i])
		}
	}
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	hostMinOS, _ := buildVersionOf(t, hostBinary(t))
	selfMinOS, _ := buildVersionOf(t, self)
	if hostMinOS != selfMinOS {
		t.Fatalf("plugin-host minos %s, this test binary %s", versionString(hostMinOS), versionString(selfMinOS))
	}
	if output, err := exec.Command("/usr/bin/codesign", "-v", hostBinary(t)).CombinedOutput(); err != nil {
		t.Fatalf("codesign -v: %v\n%s", err, output)
	}
}

func versionString(v uint32) string {
	return fmt.Sprintf("%d.%d.%d", v>>16, (v>>8)&0xff, v&0xff)
}
