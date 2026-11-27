package pluginhost

import (
	"os"
	"slices"
	"testing"

	"github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/tsdecl"
)

// 类型声明(docs/plugins/lyrimuse-plugin.d.ts)里 ctx 那一半跟真的运行时对得上:脚本在一次调用里把 ctx 和它交回的各个
// 对象上的成员名、ctx.fetch / ctx.storage.set / ctx.zlib.inflate 实际读的选项名报回来,逐个接口跟声明比,运行时多一个、
// 声明多一个都红。清单、查询、结果、错误码那一半在引擎主包的 TestPluginTypeDeclaration*。
func TestTypeDeclarationMatchesTheScriptAPI(t *testing.T) {
	t.Parallel()
	raw, err := os.ReadFile("../../../docs/plugins/lyrimuse-plugin.d.ts")
	if err != nil {
		t.Fatal(err)
	}
	decl := string(raw)

	h := startInProcess(t, nil)
	h.ready(valuePlugin(map[string]string{"x": `
		const own = (o) => Object.keys(o).sort();
		const proto = (o) => Object.getOwnPropertyNames(Object.getPrototypeOf(o)).filter((n) => n !== "constructor").sort();
		// 记下一个选项对象被读了哪些属性;values 里给的照给,别的一律是 undefined。
		const spy = (values) => {
			const read = [];
			const options = new Proxy({}, { get(_, key) {
				if (typeof key === "string" && !read.includes(key)) read.push(key);
				return values[key];
			} });
			return [read, options];
		};
		const [fetchInit, init] = spy({});
		const res = await ctx.fetch("https://lyrics.example/a", init);
		const failures = [];
		for (let i = 0; i < 2; i++) {
			try { await ctx.fetch("https://lyrics.example/b"); } catch (e) { failures.push(...own(e)); }
		}
		const verdicts = await ctx.match([{ id: "1", title: "t", artist: "a" }]);
		const [setOptions, ttl] = spy({});
		await ctx.storage.set("k", 1, ttl);
		const [inflateOptions, inflate] = spy({ format: "gzip" });
		try { await ctx.zlib.inflate(new Uint8Array(1), inflate); } catch (e) { /* 不是 gzip 数据 */ }
		const doc = ctx.xml.parse('<a x="1"><b/></a>');
		return {
			Context: own(ctx), KeyValueStorage: own(ctx.storage), HostInfo: own(ctx.host), Zlib: own(ctx.zlib), Xml: own(ctx.xml),
			FetchInit: fetchInit.sort(), FetchResponse: own(res), ResponseHeaders: proto(res.headers),
			HostError: Array.from(new Set(failures)).sort(), PluginError: own(ctx.error("NOT_FOUND")),
			MatchVerdict: own(verdicts[0]), StorageSetOptions: setOptions.sort(), InflateOptions: inflateOptions.sort(),
			XmlDocument: own(doc), XmlElement: proto(doc.documentElement), XmlAttribute: own(doc.documentElement.attributes[0]),
		};`}))
	id := h.search("x")
	h.reply(h.hostRequest("host/fetch"), textResponse(200, ""))
	h.replyError(h.hostRequest("host/fetch"), -32805, "cooling down", message{"reason": "cooldown", "retryAfterMs": 30000})
	h.replyError(h.hostRequest("host/fetch"), -32802, "too big", message{"limit": "responseBytes"})
	h.reply(h.hostRequest("host/match"), message{"verdicts": []any{message{"accepted": false, "reason": "title"}}})
	h.reply(h.hostRequest("host/storage.set"), message{})
	surface, _ := h.value(id).(message)

	if len(surface) == 0 {
		t.Fatal("脚本没把接口的成员名报回来")
	}
	for name, got := range surface {
		declared, ok := tsdecl.FieldNames(decl, name)
		if !ok {
			t.Errorf("类型声明里没有 export interface %s", name)
			continue
		}
		var actual []string
		for _, v := range got.([]any) {
			actual = append(actual, v.(string))
		}
		if len(actual) == 0 || !slices.Equal(declared, actual) {
			t.Errorf("%s 对不上:\n类型声明:%v\n运行时:  %v", name, declared, actual)
		}
	}
}
