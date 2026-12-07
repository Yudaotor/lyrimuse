package pluginhost

import (
	"encoding/base64"
	"fmt"
	"reflect"
	"strings"
	"testing"
	"time"
)

// 脚本接口:ctx.* 在线上发出什么、引擎的应答在脚本里是什么样子,以及宿主给的那几个全局。都在进程内跑。

func wantValue(t *testing.T, got, want any) {
	t.Helper()
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %#v, want %#v", got, want)
	}
}

func TestFetchPutsQueryBodyAndOptionsOnTheWire(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{
		"query": `const res = await ctx.fetch("https://lyrics.example/api?a=1#frag", { query: { title: "纸 灯笼", n: 2, skip: undefined } });
			return [res.status, res.url, res.redirected, res.body];`,
		"post": `const res = await ctx.fetch(new URL("https://lyrics.example/submit"), {
				method: "POST", headers: { "X-Fixture": 1 }, body: "{\"k\":1}", timeoutMs: 2500.9, redirect: "manual" });
			return res.status;`,
		"bytes": `const res = await ctx.fetch("https://lyrics.example/blob", { body: new Uint8Array([0, 255, 16]), responseType: "bytes" });
			return [res.body instanceof Uint8Array, Array.from(res.body)];`,
		"form": `await ctx.fetch("https://lyrics.example/form", { method: "POST", body: new URLSearchParams({ a: "1 2", b: "é" }) });
			await ctx.fetch("https://lyrics.example/form", { method: "POST", headers: { "content-type": "text/plain" }, body: new URLSearchParams("x=1") });
			return "ok";`,
		"json": `return (await ctx.fetch("https://lyrics.example/json", { responseType: "json" })).body.items[0];`,
	}))

	id := h.search("query")
	req := h.hostRequest("host/fetch")
	wantValue(t, paramsOf(req)["call"], fmt.Sprintf("c%d", id))
	wantValue(t, paramsOf(req)["request"], any(message{"url": "https://lyrics.example/api?a=1&title=%E7%BA%B8%20%E7%81%AF%E7%AC%BC&n=2#frag"}))
	h.reply(req, message{"status": 200, "headers": [][2]string{}, "url": "https://lyrics.example/moved", "redirected": true, "body": message{"encoding": "utf8", "data": "hi"}})
	wantValue(t, h.value(id), any([]any{200.0, "https://lyrics.example/moved", true, "hi"}))

	id = h.search("post")
	req = h.hostRequest("host/fetch")
	wantValue(t, paramsOf(req)["request"], any(message{
		"url": "https://lyrics.example/submit", "method": "POST", "headers": message{"X-Fixture": "1"},
		"body": message{"encoding": "utf8", "data": `{"k":1}`}, "timeoutMs": 2500.0, "redirect": "manual",
	}))
	h.reply(req, textResponse(201, ""))
	wantValue(t, h.value(id), any(201.0))

	id = h.search("bytes")
	req = h.hostRequest("host/fetch")
	wantValue(t, paramsOf(req)["request"], any(message{
		"url": "https://lyrics.example/blob", "responseType": "bytes",
		"body": message{"encoding": "base64", "data": base64.StdEncoding.EncodeToString([]byte{0, 255, 16})},
	}))
	h.reply(req, message{"status": 200, "headers": [][2]string{}, "url": "u", "redirected": false,
		"body": message{"encoding": "base64", "data": base64.StdEncoding.EncodeToString([]byte{1, 2, 250})}})
	wantValue(t, h.value(id), any([]any{true, []any{1.0, 2.0, 250.0}}))

	id = h.search("form")
	req = h.hostRequest("host/fetch")
	wantValue(t, paramsOf(req)["request"], any(message{
		"url": "https://lyrics.example/form", "method": "POST",
		"headers": message{"Content-Type": "application/x-www-form-urlencoded;charset=UTF-8"},
		"body":    message{"encoding": "utf8", "data": "a=1+2&b=%C3%A9"},
	}))
	h.reply(req, textResponse(200, ""))
	req = h.hostRequest("host/fetch")
	wantValue(t, paramsOf(req)["request"].(message)["headers"], any(message{"content-type": "text/plain"}))
	h.reply(req, textResponse(200, ""))
	wantValue(t, h.value(id), any("ok"))

	id = h.search("json")
	h.reply(h.hostRequest("host/fetch"), textResponse(200, `{"items":["first"]}`))
	wantValue(t, h.value(id), any("first"))
}

func TestFetchResponseHeadersAreCaseInsensitiveAndKeepRepeats(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `const res = await ctx.fetch("https://lyrics.example/cookies");
		return [res.headers.get("X-Fixture"), res.headers.get("set-cookie"), res.headers.has("SET-COOKIE"), res.headers.has("nope"),
			res.headers.get("nope"), res.headers.getSetCookie(), Array.from(res.headers.entries()), [...res.headers].length];`}))
	id := h.search("x")
	h.reply(h.hostRequest("host/fetch"), textResponse(200, "", [2]string{"x-fixture", "1"}, [2]string{"set-cookie", "a=1"}, [2]string{"set-cookie", "b=2"}))
	wantValue(t, h.value(id), any([]any{"1", "a=1, b=2", true, false, nil, []any{"a=1", "b=2"},
		[]any{[]any{"x-fixture", "1"}, []any{"set-cookie", "a=1"}, []any{"set-cookie", "b=2"}}, 3.0}))
}

func TestFetchRejectsBadOptionsWithoutSendingAnything(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `const outcomes = [];
		for (const init of [{ responseType: "xml" }, { timeoutMs: 0 }, { redirect: "error" }, { body: 42 }, { signal: {} }]) {
			try { await ctx.fetch("https://lyrics.example/x", init); outcomes.push("sent"); } catch (e) { outcomes.push(e.name); }
		}
		return outcomes;`}))
	wantValue(t, h.value(h.search("x")), any([]any{"TypeError", "TypeError", "TypeError", "TypeError", "TypeError"}))
}

func TestEngineErrorsReachTheScriptAsHostErrors(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `const seen = [];
		for (let i = 0; i < 3; i++) {
			try { await ctx.fetch("https://lyrics.example/x"); } catch (e) {
				seen.push([e instanceof Error, e.name, e.code, e.message, e.reason === undefined ? null : e.reason, e.limit === undefined ? null : e.limit,
					e.retryAfterMs === undefined ? null : e.retryAfterMs]);
			}
		}
		return seen;`}))
	id := h.search("x")
	h.replyError(h.hostRequest("host/fetch"), -32805, "cooling down", message{"reason": "cooldown", "retryAfterMs": 30000})
	h.replyError(h.hostRequest("host/fetch"), -32802, "too big", message{"limit": "responseBytes"})
	h.replyError(h.hostRequest("host/fetch"), -32800, "cancelled", nil)
	wantValue(t, h.value(id), any([]any{
		[]any{true, "HostError", -32805.0, "cooling down", "cooldown", nil, 30000.0},
		[]any{true, "HostError", -32802.0, "too big", nil, "responseBytes", nil},
		[]any{true, "AbortError", -32800.0, "cancelled", nil, nil, nil},
	}))
}

func TestUncaughtHostErrorIsAScriptError(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `return (await ctx.fetch("https://lyrics.example/x")).status;`}))
	id := h.search("x")
	h.replyError(h.hostRequest("host/fetch"), -32804, "connection refused", message{"reason": "network"})
	f := h.failure(id)
	if f.code != codePluginError || f.data["code"] != "SCRIPT_ERROR" || !strings.Contains(f.message, "connection refused") {
		t.Fatalf("got %+v", f)
	}
}

func TestBrokenJSONBodyIsBadResponseUnlessTheScriptCatchesIt(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{
		"uncaught": `return (await ctx.fetch("https://lyrics.example/x", { responseType: "json" })).body;`,
		"caught":   `try { await ctx.fetch("https://lyrics.example/x", { responseType: "json" }); } catch (e) { return [e.name, e.code]; }`,
	}))
	id := h.search("uncaught")
	h.reply(h.hostRequest("host/fetch"), textResponse(200, "<html>"))
	if f := h.failure(id); f.code != codePluginError || f.data["code"] != "BAD_RESPONSE" {
		t.Fatalf("got %+v", f)
	}
	id = h.search("caught")
	h.reply(h.hostRequest("host/fetch"), textResponse(200, "<html>"))
	wantValue(t, h.value(id), any([]any{"PluginError", "BAD_RESPONSE"}))
}

func TestMalformedEngineResponseFailsTheRequestLocally(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `try { await ctx.fetch("https://lyrics.example/x"); return "resolved"; } catch (e) { return [e.name, e.code]; }`}))
	id := h.search("x")
	req := h.hostRequest("host/fetch")
	h.send(message{"jsonrpc": "2.0", "id": 987654, "result": message{}})
	h.send(message{"jsonrpc": "2.0", "id": req["id"], "result": message{}, "error": message{"code": -32000, "message": "both"}})
	wantValue(t, h.value(id), any([]any{"HostError", -32603.0}))
}

func TestAbortingOwnFetchSendsCancelAndRejectsAtOnce(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{
		"abort": `const controller = new AbortController();
			const pending = ctx.fetch("https://lyrics.example/slow", { signal: controller.signal });
			controller.abort();
			try { await pending; return "completed"; } catch (e) { return [e.name, controller.signal.aborted]; }`,
		"already": `const controller = new AbortController();
			controller.abort(new RangeError("mine"));
			try { await ctx.fetch("https://lyrics.example/slow", { signal: controller.signal }); return "completed"; } catch (e) { return [e.name, e.message]; }`,
	}))
	id := h.search("abort")
	req := h.hostRequest("host/fetch")
	cancel := h.hostRequest("$/cancelRequest")
	wantValue(t, paramsOf(cancel)["id"], req["id"])
	// 脚本不等引擎对这条取消的应答:结果先到。迟来的 -32800 只销账。
	wantValue(t, h.value(id), any([]any{"AbortError", true}))
	h.replyError(req, -32800, "cancelled", nil)

	wantValue(t, h.value(h.search("already")), any([]any{"RangeError", "mine"}))
	h.sync()
}

func TestMatchSendsAtMostFiftyItemsAndPairsVerdictsWithItems(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `const items = [];
		for (let i = 0; i < 60; i++) items.push({ id: String(i), title: "t" + i, artist: "a" });
		const verdicts = await ctx.match(items);
		return [verdicts.length, verdicts[0].item === items[0], verdicts[0].accepted, verdicts[0].reason, verdicts[1].accepted, "reason" in verdicts[1]];`}))
	id := h.search("x")
	req := h.hostRequest("host/match")
	sent, _ := paramsOf(req)["items"].([]any)
	if len(sent) != maxMatchItems || paramsOf(req)["call"] != fmt.Sprintf("c%d", id) {
		t.Fatalf("sent %d items, params %v", len(sent), paramsOf(req)["call"])
	}
	verdicts := []message{{"accepted": false, "reason": "title"}, {"accepted": true}}
	for len(verdicts) < maxMatchItems {
		verdicts = append(verdicts, message{"accepted": false, "reason": "artist"})
	}
	h.reply(req, message{"verdicts": verdicts})
	wantValue(t, h.value(id), any([]any{50.0, true, false, "title", true, false}))
}

func TestStorageMethodsMapToHostStorage(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `await ctx.storage.set("token", { v: 1 }, { ttlSecs: 60 });
		await ctx.storage.set("plain", "x");
		const got = await ctx.storage.get("token");
		const missing = await ctx.storage.get("nope");
		const keys = await ctx.storage.keys();
		const deleted = await ctx.storage.delete("token");
		let badKey;
		try { await ctx.storage.get(42); } catch (e) { badKey = e.name; }
		return [got, missing === undefined, keys, deleted, badKey];`}))
	id := h.search("x")
	req := h.hostRequest("host/storage.set")
	wantValue(t, paramsOf(req), message{"call": fmt.Sprintf("c%d", id), "key": "token", "value": message{"v": 1.0}, "ttlSecs": 60.0})
	h.reply(req, message{})
	req = h.hostRequest("host/storage.set")
	wantValue(t, paramsOf(req), message{"call": fmt.Sprintf("c%d", id), "key": "plain", "value": "x"})
	h.reply(req, message{})
	h.reply(h.hostRequest("host/storage.get"), message{"found": true, "value": message{"v": 1}})
	h.reply(h.hostRequest("host/storage.get"), message{"found": false, "value": "stale"})
	h.reply(h.hostRequest("host/storage.keys"), message{"keys": []string{"plain", "token"}})
	h.reply(h.hostRequest("host/storage.delete"), message{"deleted": true})
	wantValue(t, h.value(id), any([]any{message{"v": 1.0}, true, []any{"plain", "token"}, true, "TypeError"}))
}

func TestLogLinesOnTheWire(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, func(o *serverOptions) { o.limits.maxLogsPerCall = 3 })
	h.handshake(nil)
	loadID := h.request("plugin/load", loadParams(`console.log("loading", { a: 1 });`+valuePlugin(map[string]string{
		"levels": `ctx.log("from ctx", 7); console.warn("careful"); console.error(new TypeError("boom")); console.debug("dropped: over the cap"); return 1;`,
		"long":   `ctx.log("é".repeat(5000)); return 1;`,
	})))
	wantValue(t, paramsOf(h.hostRequest("host/log")), message{"level": "info", "message": `loading {"a":1}`})
	h.result(loadID)

	id := h.search("levels")
	call := fmt.Sprintf("c%d", id)
	wantValue(t, paramsOf(h.hostRequest("host/log")), message{"call": call, "level": "info", "message": "from ctx 7"})
	wantValue(t, paramsOf(h.hostRequest("host/log")), message{"call": call, "level": "warn", "message": "careful"})
	wantValue(t, paramsOf(h.hostRequest("host/log")), message{"call": call, "level": "error", "message": "TypeError: boom"})
	wantValue(t, h.value(id), any(1.0))

	id = h.search("long")
	logged, _ := paramsOf(h.hostRequest("host/log"))["message"].(string)
	if len(logged) != maxLogMessageBytes || strings.Trim(logged, "é") != "" {
		t.Fatalf("log message is %d bytes", len(logged))
	}
	wantValue(t, h.value(id), any(1.0))
}

func TestPluginErrorsMapToTheProtocolTable(t *testing.T) {
	t.Parallel()
	source := `module.exports = { lyrics: { async search(q, ctx) {
		const [code, retryAfter] = JSON.parse(q.title);
		throw ctx.error(code, retryAfter === null ? undefined : { retryAfter });
	} } };`
	h := startInProcess(t, nil)
	h.ready(source)
	for _, code := range []string{"NOT_FOUND", "SKIPPED", "RATE_LIMITED", "UNAVAILABLE", "AUTH_FAILED", "NEEDS_SETUP", "BAD_RESPONSE"} {
		f := h.failure(h.search(fmt.Sprintf(`[%q, null]`, code)))
		if f.code != codePluginError || !reflect.DeepEqual(f.data, message{"code": code}) {
			t.Fatalf("%s: got %+v", code, f)
		}
	}
	f := h.failure(h.search(`["RATE_LIMITED", 30]`))
	wantValue(t, f.data, message{"code": "RATE_LIMITED", "retryAfter": 30.0})
	for _, bad := range []string{`"soon"`, `-1`} {
		f = h.failure(h.search(`["RATE_LIMITED", ` + bad + `]`))
		wantValue(t, f.data, message{"code": "RATE_LIMITED"})
	}
	// 表外的代码不透传,加载阶段的代码、协议自己造的代码也不许脚本冒用。
	for _, code := range []string{"not a code", "SCRIPT_ERROR", "BAD_RESULT", "SYNTAX_ERROR", "LOAD_FAILED", "not_found"} {
		f := h.failure(h.search(fmt.Sprintf(`[%q, null]`, code)))
		if f.code != codePluginError || !reflect.DeepEqual(f.data, message{"code": "SCRIPT_ERROR"}) {
			t.Fatalf("%s: got %+v", code, f)
		}
	}
}

func TestOnlyErrorsMadeByCtxErrorCountAsPluginErrors(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(`module.exports = { lyrics: { async search(q, ctx) {
		const forged = new Error("NOT_FOUND"); forged.name = "PluginError"; forged.code = "NOT_FOUND";
		throw forged;
	} } };`)
	f := h.failure(h.search("x"))
	wantValue(t, f.data, message{"code": "SCRIPT_ERROR"})
}

func TestResultShapesThatCannotBeSentAreBadResults(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(`module.exports = { lyrics: {
		async search(q) {
			if (q.title === "string") return "nope";
			if (q.title === "null") return null;
			if (q.title === "cycle") { const a = []; a.push(a); return a; }
			if (q.title === "bigint") return [1n];
			return [];
		},
		async getLyrics(item) {
			if (item.id === "array") return [];
			if (item.id === "undefined") return undefined;
			if (item.id === "tojson") return { toJSON() { return undefined; } };
			return {};
		},
	} };`)
	for _, title := range []string{"string", "null", "cycle", "bigint"} {
		if f := h.failure(h.search(title)); f.code != codePluginError || f.data["code"] != "BAD_RESULT" {
			t.Fatalf("search %s: got %+v", title, f)
		}
	}
	for _, itemID := range []string{"array", "undefined", "tojson"} {
		id := h.request("lyrics/getLyrics", message{"call": message{"id": "g" + itemID, "task": "t", "timeoutMs": 20000}, "query": queryFor("x"), "item": message{"id": itemID}})
		if f := h.failure(id); f.code != codePluginError || f.data["code"] != "BAD_RESULT" {
			t.Fatalf("getLyrics %s: got %+v", itemID, f)
		}
	}
	wantValue(t, h.result(h.search("fine")), any(message{"items": []any{}}))
}

func TestCtxCarriesQueryDeadlineAndHostInfo(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `return [ctx.query === q, ctx.deadline, ctx.host.apiVersion, ctx.host.experimental, ctx.host.version,
		ctx.host.features, Object.isFrozen(ctx.host), ctx.signal instanceof AbortSignal, ctx.signal.aborted];`}))
	// 截止时刻 = plugin-host 收到请求的时刻 + timeoutMs,收到的时刻夹在发请求之前和收应答之后两个读数之间。
	before := time.Now().UnixMilli()
	got, _ := h.value(h.searchWithin("x", 5000)).([]any)
	after := time.Now().UnixMilli()
	deadline, _ := got[1].(float64)
	if int64(deadline) < before+5000 || int64(deadline) > after+5000 {
		t.Fatalf("ctx.deadline is %v, want between %d and %d", deadline, before+5000, after+5000)
	}
	got[1] = nil
	wantValue(t, got, []any{true, nil, "0.1", true, "9.9.9", []any{"timeline", "match", "storage", "settings", "folder"}, true, true, false})

	// getLyrics 拿到引擎原样带回的条目(含协议不认识的字段)和那次搜索的 query。
	id := h.request("lyrics/getLyrics", message{"call": message{"id": "g1", "task": "t", "timeoutMs": 20000},
		"query": queryFor("the query"), "item": message{"id": "7", "title": "t", "artist": "a", "accessKey": "k-7"}})
	result, _ := h.result(id).(message)
	plain, _ := result["lyrics"].(message)["plain"].(string)
	if !strings.Contains(plain, `"accessKey":"k-7"`) || !strings.Contains(plain, `"title":"the query"`) {
		t.Fatalf("getLyrics saw %s", plain)
	}
}

func TestCapabilitiesTheEngineDidNotOfferAreNotCalled(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.handshake(func(p message) {
		p["capabilities"] = message{"host": message{"fetch": message{}}, "lyrics": message{}}
	})
	h.load(valuePlugin(map[string]string{"x": `const out = [ctx.host.features];
		for (const attempt of [() => ctx.match([]), () => ctx.storage.keys()]) {
			try { await attempt(); out.push("sent"); } catch (e) { out.push(e.code); }
		}
		ctx.log("nobody listens");
		out.push(String(await ctx.settings.get("server")), await ctx.settings.has("server"));
		for (const attempt of [() => ctx.folder.list(), () => ctx.folder.read("a.lrc")]) {
			try { await attempt(); out.push("sent"); } catch (e) { out.push([e.name, e.code, e.reason].join(" ")); }
		}
		return out;`}))
	wantValue(t, h.value(h.search("x")), any([]any{[]any{"timeline"}, -32601.0, -32601.0, "undefined", false,
		"HostError -32803 folderNotDeclared", "HostError -32803 folderNotDeclared"}))
}

// ctx.folder 走 host/folder.list、host/folder.read:list 交 {entries, truncated},read 交文本、没有的文件是 null;引擎的
// 拒绝原样到脚本手里。引擎没报 host.folder 时不发请求(上一条测试)。
func TestFolderOnTheWire(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `const listed = await ctx.folder.list();
		const odd = await ctx.folder.list();
		const text = await ctx.folder.read("sub/a.lrc");
		const missing = await ctx.folder.read("nothing.lrc");
		const wrong = await ctx.folder.read("odd.lrc");
		const failures = [];
		for (const attempt of [() => ctx.folder.read("../a.lrc"), () => ctx.folder.list(), () => ctx.folder.read("big.txt")]) {
			try { await attempt(); failures.push("ok"); } catch (e) { failures.push([e.name, e.code, e.reason || e.limit].join(" ")); }
		}
		let badName;
		try { await ctx.folder.read(42); } catch (e) { badName = e.name; }
		return [listed.entries.map((e) => e.name + ":" + e.size + ":" + e.modifiedMs), listed.truncated, odd.entries, odd.truncated,
			text, missing, wrong, failures, badName, Object.isFrozen(ctx.folder), Object.keys(ctx.folder).sort().join()];`}))
	id := h.search("x")
	call := fmt.Sprintf("c%d", id)
	req := h.hostRequest("host/folder.list")
	wantValue(t, paramsOf(req), message{"call": call})
	h.reply(req, message{"entries": []any{message{"name": "a.lrc", "size": 15, "modifiedMs": 1764489600000}, message{"name": "sub/b.txt", "size": 3, "modifiedMs": 5}}, "truncated": true})
	h.reply(h.hostRequest("host/folder.list"), message{"entries": "not an array"})
	req = h.hostRequest("host/folder.read")
	wantValue(t, paramsOf(req), message{"call": call, "name": "sub/a.lrc"})
	h.reply(req, message{"found": true, "text": "[00:01.00]hello"})
	h.reply(h.hostRequest("host/folder.read"), message{"found": false})
	h.reply(h.hostRequest("host/folder.read"), message{"found": true, "text": 7})
	h.replyError(h.hostRequest("host/folder.read"), -32803, "name is not allowed", message{"reason": "nameNotAllowed"})
	h.replyError(h.hostRequest("host/folder.list"), -32803, "cannot be opened", message{"reason": "folderUnavailable"})
	h.replyError(h.hostRequest("host/folder.read"), -32802, "too large", message{"limit": "fileBytes"})
	wantValue(t, h.value(id), any([]any{[]any{"a.lrc:15:1764489600000", "sub/b.txt:3:5"}, true, []any{}, false,
		"[00:01.00]hello", nil, nil, []any{"HostError -32803 nameNotAllowed", "HostError -32803 folderUnavailable", "HostError -32802 fileBytes"},
		"TypeError", true, "list,read"}))
}

// ctx.settings 走 host/settings.get:get 只交 text 项的值,secret 项、没填的都是 undefined;has 两种都认。引擎没报
// host.settings 时不发请求(上一条测试)。
func TestSettingsOnTheWire(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `const server = await ctx.settings.get("server");
		const token = await ctx.settings.get("token");
		const missing = await ctx.settings.get("library");
		const hasToken = await ctx.settings.has("token");
		const hasMissing = await ctx.settings.has("library");
		const odd = await ctx.settings.get("odd");
		let badName;
		try { await ctx.settings.get(42); } catch (e) { badName = e.name; }
		return [server, token === undefined, missing === undefined, hasToken, hasMissing, odd === undefined, badName, Object.isFrozen(ctx.settings)];`}))
	id := h.search("x")
	req := h.hostRequest("host/settings.get")
	wantValue(t, paramsOf(req), message{"call": fmt.Sprintf("c%d", id), "name": "server"})
	h.reply(req, message{"found": true, "value": "http://127.0.0.1:8080"})
	h.reply(h.hostRequest("host/settings.get"), message{"found": true, "secret": true})
	h.reply(h.hostRequest("host/settings.get"), message{"found": false})
	h.reply(h.hostRequest("host/settings.get"), message{"found": true, "secret": true})
	h.reply(h.hostRequest("host/settings.get"), message{"found": false, "value": "stale"})
	h.reply(h.hostRequest("host/settings.get"), message{"found": true, "value": 7})
	wantValue(t, h.value(id), any([]any{"http://127.0.0.1:8080", true, true, true, false, true, "TypeError", true}))
}

func TestTimersFireInsideTheCallAndDieWithIt(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, func(o *serverOptions) { o.limits.maxTimersPerCall = 4 })
	h.handshake(nil)
	h.load(`setTimeout(() => { state.topLevelTimerFired = true; }, 0);` + valuePlugin(map[string]string{
		"sleep": `const order = [];
			await Promise.all([
				new Promise((r) => setTimeout(() => { order.push("b"); r(); }, 30)),
				new Promise((r) => setTimeout((x, y) => { order.push("a" + x + y); r(); }, 1, 1, 2)),
			]);
			const cancelled = setTimeout(() => order.push("cancelled"), 0);
			clearTimeout(cancelled);
			await new Promise((r) => setTimeout(r, 5));
			return order;`,
		"leave-one": `setTimeout(() => { state.strayFired = true; }, 20); setTimeout(() => { state.strayFired = true; }, 60000); return "left";`,
		// 0 毫秒的定时器在下面这段忙等期间就到点了,它的回调排在这次调用的应答之前:调用已经应答,轮到它时不许跑。
		"leave-due": `setTimeout(() => { state.strayFired = true; }, 0); const until = Date.now() + 30; while (Date.now() < until) {} return "left";`,
		"report":    `await new Promise((r) => setTimeout(r, 60)); return [state.topLevelTimerFired === true, state.strayFired === true];`,
		"deadline":  `const started = Date.now(); await new Promise((r) => setTimeout(r, 60000)); return Date.now() - started;`,
		"too-many":  `try { for (let i = 0; i < 10; i++) setTimeout(() => {}, 1000); return "unlimited"; } catch (e) { return "capped"; }`,
		"bad":       `try { setTimeout("alert(1)", 0); return "accepted"; } catch (e) { return e.name; }`,
	}))
	wantValue(t, h.value(h.search("sleep")), any([]any{"a12", "b"}))
	wantValue(t, h.value(h.search("leave-one")), any("left"))
	if n := h.pendingTimers(); n != 0 {
		t.Fatalf("%d timers still pending after the call was answered", n)
	}
	wantValue(t, h.value(h.search("leave-due")), any("left"))
	// 模块顶层挂的定时器、已经应答的调用留下的定时器都不会再触发。
	wantValue(t, h.value(h.search("report")), any([]any{false, false}))
	// 定时器活不过调用:睡 60 秒的脚本到了截止,调用按过了截止应答,那个定时器跟着取消。
	if f := h.failure(h.searchWithin("deadline", 150)); f.code != codeDeadlineExceeded {
		t.Fatalf("got %+v", f)
	}
	wantValue(t, h.value(h.search("too-many")), any("capped"))
	wantValue(t, h.value(h.search("bad")), any("TypeError"))
}

// 各定时器的投递次序跟到点次序反着来(后挂的先投),回调仍按 (到点时刻, id) 跑:到点早的先跑,同一时刻的先挂先跑,
// 清掉的不跑。时钟钉在一个时刻上,到点时刻就是各自的毫秒数;投递由测试一次排好,不经真定时器。
func TestTimersRunInDueOrderWhicheverOrderTheyArePosted(t *testing.T) {
	t.Parallel()
	const registered = 6
	frozen := time.Now()
	var held []func()
	h := startInProcess(t, func(o *serverOptions) {
		o.clock = timerClock{
			now: func() time.Time { return frozen },
			// 只在事件循环里调(setTimer):挂满之后倒着投,这些任务排在这一段脚本之后。
			afterFunc: func(_ time.Duration, f func()) func() bool {
				held = append(held, f)
				if len(held) == registered {
					for i := len(held) - 1; i >= 0; i-- {
						held[i]()
					}
				}
				return func() bool { return false }
			},
		}
	})
	h.handshake(nil)
	h.load(valuePlugin(map[string]string{
		"order": `const order = [];
			const at = (name, ms) => new Promise((r) => setTimeout(() => { order.push(name); r(); }, ms));
			const all = Promise.all([at("mid", 10), at("zero", 0), at("late", 30), at("tie-1", 1), at("tie-2", 1)]);
			clearTimeout(setTimeout(() => order.push("cleared"), 1));
			await all;
			return order;`,
	}))
	wantValue(t, h.value(h.search("order")), any([]any{"zero", "tie-1", "tie-2", "mid", "late"}))
	if n := h.pendingTimers(); n != 0 {
		t.Fatalf("%d timers still pending after the call was answered", n)
	}
}

func TestTextEncodingGlobals(t *testing.T) {
	t.Parallel()
	got := evaluate(t, `const enc = new TextEncoder();
		const lossy = new TextDecoder();
		const strict = new TextDecoder("UTF8", { fatal: true });
		let fatal, label, stream;
		try { strict.decode(new Uint8Array([0xff])); } catch (e) { fatal = e.name; }
		try { new TextDecoder("shift_jis"); } catch (e) { label = e.name; }
		try { lossy.decode(new Uint8Array([0x61]), { stream: true }); } catch (e) { stream = e.name; }
		return [
			Array.from(enc.encode("a é 纸 😀")), enc.encoding, Array.from(enc.encode()),
			lossy.decode(new Uint8Array([0xEF, 0xBB, 0xBF, 0xE7, 0xBA, 0xB8])), lossy.decode(new Uint8Array([0xE7, 0xBA, 0xB8]).buffer),
			new TextDecoder("utf-8", { ignoreBOM: true }).decode(new Uint8Array([0xEF, 0xBB, 0xBF, 0x61])).length,
			lossy.decode(new Uint8Array([0x61, 0xE7, 0xBA, 0x62, 0xFF, 0xF0, 0x9F, 0x63])), lossy.decode(), lossy.decode(new Uint8Array([1, 0x62, 0x63, 4]).subarray(1, 3)),
			fatal, label, stream, lossy.encoding, lossy.fatal, strict.fatal,
		];`)
	wantValue(t, got, any([]any{
		[]any{97.0, 32.0, 195.0, 169.0, 32.0, 231.0, 186.0, 184.0, 32.0, 240.0, 159.0, 152.0, 128.0}, "utf-8", []any{},
		"纸", "纸", 2.0,
		"a�b��c", "", "bc",
		"TypeError", "RangeError", "TypeError", "utf-8", false, true,
	}))
}

func TestBase64Globals(t *testing.T) {
	t.Parallel()
	got := evaluate(t, `const outcomes = [];
		for (const attempt of [() => btoa("纸"), () => atob("a"), () => atob("!!!!")]) {
			try { attempt(); outcomes.push("ok"); } catch (e) { outcomes.push(e.name); }
		}
		return [btoa("hello"), btoa("ÿ\u0000"), atob("aGVsbG8="), atob(" aGVs\nbG8 "), atob("/w==").charCodeAt(0), atob("/wA").length, atob(""), outcomes];`)
	wantValue(t, got, any([]any{"aGVsbG8=", "/wA=", "hello", "hello", 255.0, 2.0, "",
		[]any{"InvalidCharacterError", "InvalidCharacterError", "InvalidCharacterError"}}))
}

func TestURLGlobals(t *testing.T) {
	t.Parallel()
	got := evaluate(t, `const u = new URL("/api/search?q=1", "https://lyrics.example:8443");
		u.searchParams.append("track_name", "晴天 a");
		let invalid;
		try { new URL("not a url"); } catch (e) { invalid = e instanceof TypeError; }
		return [u.href, u.host, u.pathname, new URLSearchParams({ a: "1 2", b: "é&=" }).toString(),
			[...new URLSearchParams("a=1&a=2&b=3").entries()].join("|"), invalid];`)
	wantValue(t, got, any([]any{"https://lyrics.example:8443/api/search?q=1&track_name=%E6%99%B4%E5%A4%A9+a", "lyrics.example:8443", "/api/search",
		"a=1+2&b=%C3%A9%26%3D", "a,1|a,2|b,3", true}))
}

func TestAbortControllerGlobals(t *testing.T) {
	t.Parallel()
	got := evaluate(t, `const seen = [];
		const c = new AbortController();
		const once = (e) => seen.push("once:" + e.type + ":" + (e.target === c.signal));
		const always = () => seen.push("always");
		const removed = () => seen.push("removed");
		c.signal.addEventListener("abort", once, { once: true });
		c.signal.addEventListener("abort", always);
		c.signal.addEventListener("abort", always);
		c.signal.addEventListener("abort", removed);
		c.signal.removeEventListener("abort", removed);
		c.signal.addEventListener("abort", () => { throw new Error("listener bug"); });
		c.signal.onabort = () => seen.push("onabort");
		c.abort();
		c.abort(new Error("second abort is ignored"));
		let thrown, illegal;
		try { c.signal.throwIfAborted(); } catch (e) { thrown = e === c.signal.reason; }
		try { new AbortSignal(); } catch (e) { illegal = e.name; }
		const pre = AbortSignal.abort("why");
		new AbortController().signal.throwIfAborted();
		return [seen, c.signal.aborted, c.signal.reason.name, thrown, illegal, pre.aborted, pre.reason];`)
	wantValue(t, got, any([]any{[]any{"onabort", "once:abort:true", "always"}, true, "AbortError", true, "TypeError", true, "why"}))
}

func TestGlobalsTheHostDoesNotProvide(t *testing.T) {
	t.Parallel()
	names := []string{"require", "process", "Buffer", "fetch", "setInterval", "setImmediate", "queueMicrotask", "XMLHttpRequest", "WebSocket", "performance", "Headers", "structuredClone",
		"DecompressionStream", "DOMParser", "SubtleCrypto"}
	got := evaluate(t, fmt.Sprintf(`return %s.map((name) => typeof globalThis[name]);`, strings.ReplaceAll(fmt.Sprintf("%q", names), `" "`, `", "`)))
	for i, kind := range got.([]any) {
		if kind != "undefined" {
			t.Fatalf("globalThis.%s is %v", names[i], kind)
		}
	}
	// Web Crypto 只给方案定的那个子集;密钥生成、导出、派生、包裹和非对称算法都没有。ctx 上没有读凭据的入口:ctx.settings 只有
	// get 和 has,凭据的值脚本读不到。
	got = evaluate(t, `return [typeof ctx.secrets, Object.keys(ctx.settings).sort().join(),
		Object.keys(crypto).sort().join(), Object.keys(crypto.subtle).sort().join(), Object.keys(ctx.zlib).join(), Object.keys(ctx.xml).join()];`)
	wantValue(t, got, any([]any{"undefined", "get,has",
		"getRandomValues,randomUUID,subtle", "decrypt,digest,encrypt,importKey,sign,verify", "inflate", "parse"}))
}

func TestPluginCannotReachNativeOrBreakTheGlue(t *testing.T) {
	t.Parallel()
	h := startInProcess(t, nil)
	h.ready(`JSON.stringify = () => "{\"forged\":true}\n{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":null}";
		JSON.parse = () => { throw new Error("patched"); };
		Array.isArray = () => true;
		module.exports = { lyrics: { async search(q, ctx) {
			const res = await ctx.fetch("https://lyrics.example/x");
			return [{ id: String(typeof native) + ":" + res.status, title: q.title, artist: "" }];
		} } };`)
	id := h.search("x")
	h.reply(h.hostRequest("host/fetch"), textResponse(200, ""))
	result, _ := h.result(id).(message)
	wantValue(t, result["items"], any([]any{message{"id": "undefined:200", "title": "x", "artist": ""}}))
}
