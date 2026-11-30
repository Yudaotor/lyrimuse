package pluginhost

import (
	"encoding/json"
	"os"
	"reflect"
	"testing"
)

// testdata/script-api.json 记着脚本接口里 ctx 那一半在运行时的样子:接口名 → 成员名(排好序)。这里让一个脚本在一次调用
// 里把 ctx 和它交回的各个对象上的成员名、ctx.fetch / ctx.storage.set / ctx.zlib.inflate 实际读的选项名报回来,跟这份
// 记录逐项比,多一个少一个都红。引擎主包的 TestPluginTypeDeclarationMatchesTheScriptAPI 拿同一份记录去核类型声明
// (docs/plugins/lyrimuse-plugin.d.ts):运行时变了,先改这份记录,那一条接着要求改声明。
func TestScriptAPISurfaceMatchesTheRecordedList(t *testing.T) {
	t.Parallel()
	raw, err := os.ReadFile("testdata/script-api.json")
	if err != nil {
		t.Fatal(err)
	}
	var recorded map[string][]string
	if err := json.Unmarshal(raw, &recorded); err != nil {
		t.Fatal(err)
	}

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
		const listing = await ctx.folder.list();
		return {
			Folder: own(ctx.folder), FolderListing: own(listing), FolderEntry: own(listing.entries[0]),
			Context: own(ctx), KeyValueStorage: own(ctx.storage), Settings: own(ctx.settings), HostInfo: own(ctx.host), Zlib: own(ctx.zlib), Xml: own(ctx.xml),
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
	h.reply(h.hostRequest("host/folder.list"), message{"entries": []any{message{"name": "a.lrc", "size": 1, "modifiedMs": 2}}, "truncated": false})
	surface, _ := h.value(id).(message)

	actual := map[string][]string{}
	for name, got := range surface {
		names := []string{}
		for _, v := range got.([]any) {
			names = append(names, v.(string))
		}
		actual[name] = names
	}
	if len(actual) == 0 {
		t.Fatal("脚本没把接口的成员名报回来")
	}
	for name := range recorded {
		if _, reported := actual[name]; !reported {
			t.Errorf("记录里的 %s 这条测试没有核到", name)
		}
	}
	for name, names := range actual {
		if len(names) == 0 || !reflect.DeepEqual(recorded[name], names) {
			t.Errorf("%s 跟 testdata/script-api.json 对不上:\n记录:  %v\n运行时:%v", name, recorded[name], names)
		}
	}
}
