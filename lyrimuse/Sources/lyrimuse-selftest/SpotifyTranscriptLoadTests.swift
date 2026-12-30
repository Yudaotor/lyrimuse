import Foundation
import JavaScriptCore
import LyrimuseCore
@testable import LyrimuseCore

private typealias L = SpotifyWebTranscriptLoader
private typealias E = SpotifyWebEpisodeProbe

/// 替用户点「转录」那条路:什么时候开、一集试几次、多久放弃,以及页面脚本每一步做什么(见 02 章决策 422)。
func spotifyTranscriptLoadTests() {
    staticTranscriptStatus()
    loaderSteps()
    loaderPageScript()
    loaderWiring()
}

private func staticTranscriptStatus() {
    func doc(_ status: Int, _ sentences: [E.Transcript.Sentence]) -> E.Transcript {
        E.Transcript(episodeID: "1", status: status, originalDuration: 60, sentences: sentences)
    }
    let timed = [E.Transcript.Sentence(startMs: 0, text: "a b", words: []), .init(startMs: 900, text: "c", words: [])]
    let wordsOnly = [E.Transcript.Sentence(startMs: 0, text: "a b", words: [.init(startMs: 0, numChars: 2), .init(startMs: 400, numChars: 1)])]
    let flat = [E.Transcript.Sentence(startMs: 0, text: "a", words: [.init(startMs: 0, numChars: 1)]), .init(startMs: 0, text: "b", words: [])]
    expectEqual([doc(1, timed), doc(1, wordsOnly), doc(1, flat), doc(1, []), doc(0, timed), doc(2, flat), doc(3, timed)].map(\.isSynced),
                [true, true, false, false, false, true, true], "Spotify 静态文字稿: 带时间的可用,全在同一刻的、没有句子的不可用")
}

/// 假浏览器:按顺序交回答案,记下收到的命令。
private final class FakeBrowser: @unchecked Sendable {
    var answers: [String?] = []
    var commands: [L.Command] = []
    var delivered: [String] = []
    var locked = false
    var onLoad: (() -> Void)?
    /// 排定的那些步,由测试决定什么时候跑。
    var queued: [@Sendable () -> Void] = []

    func loader(queues: Bool = false) -> L {
        let hold: @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void = { [self] _, work in queued.append(work) }
        return L(run: { [self] (command: L.Command, _: L.Browser) -> String? in
            commands.append(command)
            guard command == .load else { return "NOTFOUND" }
            onLoad?()
            return answers.isEmpty ? "LOADING" : answers.removeFirst()
        }, deliver: { [self] transcript, episode in delivered.append(transcript.episodeID + "@" + episode.id) },
        isLocked: { [self] in locked }, after: queues ? hold : nil)
    }

    var loads: Int { commands.filter { $0 == .load }.count }
    var unloads: Int { commands.filter { $0 == .unload }.count }
}

private func loaderSteps() {
    let safari = L.Browser(bundleID: "com.apple.Safari", family: .safari)
    let zen = L.Browser(bundleID: "app.zen-browser.zen", family: nil)
    let t0 = Date(timeIntervalSince1970: 2_000_000)
    func episode(_ id: String) -> SpotifyEpisodes.Episode { SpotifyEpisodes.Episode(id: id, title: "Ep " + id, show: "Show", webBundleID: "com.apple.Safari") }
    func text(_ id: String) -> String { "spotify:episode:\(id)\u{1f}1\u{1f}60000\u{1e}rs\u{1f}Hello\u{1f}" }

    // 拿到就交付、结案,这一集不再试
    do {
        let b = FakeBrowser(), l = b.loader()
        expectEqual(l.want(episode("1"), browser: safari, now: t0), false, "转录加载: 没有界面在看不开")
        l.setWatched(true)
        b.locked = true
        expectEqual(l.want(episode("1"), browser: safari, now: t0), false, "转录加载: 锁屏不开")
        b.locked = false
        expectEqual([l.want(episode("1"), browser: safari, now: t0), l.want(episode("1"), browser: safari, now: t0 + 1)], [true, true],
                    "转录加载: 条件齐了就开,加载中每拍续着")
        b.answers = [nil, "LOADING", text("1")]
        expectEqual([l.step(now: t0 + 1), l.step(now: t0 + 2), l.step(now: t0 + 3)], [0.5, 2, nil], "转录加载: 没好就过一会儿再问,拿到就停")
        expectEqual([b.delivered, [String(b.loads), String(b.unloads)]], [["1@1"], ["3", "1"]], "转录加载: 交付一次,再给每一页发一次拆除")
        expectEqual([l.want(episode("1"), browser: safari, now: t0 + 9), l.want(episode("1"), browser: zen, now: t0 + 9)], [false, false],
                    "转录加载: 一集只试一次,换个浏览器也不再试")
        expectEqual(l.want(episode("2"), browser: safari, now: t0 + 10), true, "转录加载: 换一集照样试")
    }
    // 放弃的几种
    for (name, answers, steps) in [("页面说没有", ["LOADING", "FAILED"], 2), ("读不懂", ["???"], 1),
                                   ("页面不在了", ["NOTFOUND", nil, "NOTFOUND", "", "NOTFOUND", nil, "NOTFOUND"], 7)] as [(String, [String?], Int)] {
        let b = FakeBrowser(), l = b.loader()
        l.setWatched(true)
        b.answers = answers
        l.want(episode("1"), browser: safari, now: t0)
        var n = 0
        repeat { n += 1 } while l.step(now: t0 + Double(n) * 0.1) != nil && n < 20
        expectEqual([n, b.unloads, b.delivered.count], [steps, 1, 0], "转录加载: \(name)就放弃并拆掉")
        expectEqual(l.want(episode("1"), browser: safari, now: t0 + 5), false, "转录加载: \(name)之后不再试")
    }
    // 中间读到一次就重新数
    do {
        let b = FakeBrowser(), l = b.loader()
        l.setWatched(true)
        let no = "NOTFOUND"
        b.answers = [no, no, no, no, "LOADING", no, no, no, no, "LOADING"]
        l.want(episode("1"), browser: safari, now: t0)
        expectEqual((1...10).allSatisfy { l.step(now: t0 + Double($0) * 0.1) != nil }, true, "转录加载: 页面说没有要连着才算")
    }
    // 浏览器一直不回:不算落空,页面缓过来照样拿得到;一直不回到上限为止
    do {
        let b = FakeBrowser(), l = b.loader()
        l.setWatched(true)
        b.answers = Array(repeating: nil, count: 20) + [text("1")]
        l.want(episode("1"), browser: safari, now: t0)
        var n = 0
        repeat { n += 1; l.want(episode("1"), browser: safari, now: t0 + Double(n) * 6) } while l.step(now: t0 + Double(n) * 6) != nil && n < 40
        expectEqual([n, b.delivered.count], [21, 1], "转录加载: 页面卡住两分钟不放弃")
        b.answers = Array(repeating: nil, count: 60)
        l.want(episode("2"), browser: safari, now: t0)
        n = 0
        repeat { n += 1; l.want(episode("2"), browser: safari, now: t0 + Double(n) * 6) } while l.step(now: t0 + Double(n) * 6) != nil && n < 60
        expectEqual([n, l.want(episode("2"), browser: safari, now: t0 + 400) ? 1 : 0], [30, 0], "转录加载: 一直不回也只到 180 秒")
        expectEqual([L.pageSaid("NOTFOUND", after: 0.1), L.pageSaid("NOTFOUND", after: 2.01), L.pageSaid("LOADING", after: 3), L.pageSaid(nil, after: 1)],
                    ["NOTFOUND", nil, "LOADING", nil], "转录加载: 扩展等满标签页时限才回的 NOTFOUND 是没回")
    }
    // 暂停又接着放:上一次排好的那一步作废,只剩一条在问
    do {
        let b = FakeBrowser(), l = b.loader(queues: true)
        l.setWatched(true)
        for _ in 0..<3 {
            l.want(episode("1"), browser: safari)
            l.stop()
        }
        l.want(episode("1"), browser: safari)
        for round in 1...4 {
            let due = b.queued
            b.queued = []
            due.forEach { $0() }
            expectEqual([b.loads, b.queued.count], [round, 1], "转录加载: 停过三次再放,第 \(round) 轮只问一次")
        }
    }
    // 超时;被打断的用时累加
    do {
        let b = FakeBrowser(), l = b.loader()
        l.setWatched(true)
        l.want(episode("1"), browser: safari, now: t0)
        let mid = t0 + 100
        l.want(episode("1"), browser: safari, now: mid)
        expectEqual(l.step(now: mid) != nil, true, "转录加载: 没到上限接着等")
        l.stop(now: mid)
        expectEqual([b.unloads, l.step(now: mid) == nil ? 1 : 0], [1, 1], "转录加载: 喊停当场拆,不再走")
        l.stop(now: mid)
        expectEqual(b.unloads, 1, "转录加载: 没在加载时喊停不碰浏览器")
        let again = t0 + 500
        expectEqual(l.want(episode("1"), browser: safari, now: again), true, "转录加载: 被打断不算试过")
        l.want(episode("1"), browser: safari, now: again + 79)
        expectEqual(l.step(now: again + 79) != nil, true, "转录加载: 接着用剩下的时间")
        l.want(episode("1"), browser: safari, now: again + 80)
        expectEqual([l.step(now: again + 80) == nil, l.want(episode("1"), browser: safari, now: again + 81)], [true, false],
                    "转录加载: 加起来满 180 秒放弃,不再试")
        expectEqual([b.loads, b.unloads], [2, 2], "转录加载: 超时那一步不再问页面,只拆")
    }
    // 没人续、锁屏、没界面看、换集、换浏览器:都拆,都不算试过
    let stops: [(String, (FakeBrowser, L) -> Void)] = [
        ("没人续", { _, l in l.step(now: t0 + 6.1) }),
        ("锁屏", { b, l in b.locked = true; l.step(now: t0 + 1); b.locked = false }),
        ("没有界面在看", { _, l in l.setWatched(false); l.setWatched(true) }),
        ("换了一集", { _, l in l.want(episode("2"), browser: safari, now: t0 + 1) }),
        ("换了浏览器", { _, l in l.want(episode("1"), browser: zen, now: t0 + 1) }),
    ]
    for (name, act) in stops {
        let b = FakeBrowser(), l = b.loader()
        l.setWatched(true)
        l.want(episode("1"), browser: safari, now: t0)
        act(b, l)
        expectEqual([b.loads, b.unloads], [0, 1], "转录加载: \(name)就拆,不再问页面")
        expectEqual(l.want(episode("1"), browser: safari, now: t0 + 20), true, "转录加载: \(name)不算试过")
    }
    // 走这一步的时候喊停:答案作废
    do {
        let b = FakeBrowser(), l = b.loader()
        l.setWatched(true)
        l.want(episode("1"), browser: safari, now: t0)
        b.answers = [text("1")]
        b.onLoad = { l.stop(now: t0 + 1) }
        expectEqual([l.step(now: t0 + 1) == nil, b.delivered.isEmpty, b.unloads == 1], [true, true, true], "转录加载: 走到一半喊停,那一步的答案不要")
    }
    // 别集的文字稿不交付
    expectEqual([L.answer(text("2"), episodeID: "1"), L.answer("LOADING\n", episodeID: "1"), L.answer("", episodeID: "1")],
                [.nothing, .loading, .nothing], "转录加载: 答案按单集核对")
}

/// 内嵌页的假页面。`__frame` 里的东西由测试一步步放进去,`Date.now` 由测试拨。
private let loadPage = #"""
var window = this, __now = 1000000, __timers = [], __frames = [], __clicks = 0, __frameQueries = [], __tab = null, __h1 = false, __noDoc = false;
Date.now = function() { return __now; };
var setTimeout = function(f, ms) { __timers.push({ f: f, ms: ms }); return __timers.length; };
var console = {}, setInterval = function() {}, navigator = {};
window.addEventListener = function() {};
var browser = { runtime: { onMessage: { addListener: function() {} }, sendMessage: function() { return { catch: function() {} }; } } };
var __uri = 'spotify:episode:1111111111111111111111', __paused = false, __len = 60000;
var __api = { getState: function() { return { isPaused: __paused, item: { uri: __uri, type: 'episode', name: 'Ep' } }; }, getQueue: function() { return null; } };
var __mainQueries = [];
function __q(key, data, status) { return { queryKey: key, state: { data: data, status: status } }; }
function __client(list) { return { getQueryCache: function() { return { getAll: list }; } }; }
var __widget = { '__reactFiber$a': { memoizedProps: { playerAPI: __api, client: __client(function() { return __mainQueries; }) }, return: null } };
function __useLen() { __mainQueries = [__q(['useEpisodeOrChapter', __uri], { uri: __uri, duration: { milliseconds: __len } })]; }
__useLen();
var __frameDoc = { querySelector: function(q) {
    if (q === '[data-testid=transcript-tab]') return __tab;
    if (q === 'main h1') return __h1 ? {} : null;
    if (q === '#main') return { '__reactContainer$b': { memoizedProps: null, return: { memoizedProps: { client: __client(function() { return __frameQueries; }) }, return: null } } };
    return null; } };
function __makeTab(disabled) { return { getAttribute: function(n) { return n === 'aria-disabled' ? disabled : null; }, click: function() { __clicks++; } }; }
var document = { title: '', body: { appendChild: function(f) { __frames.push(f); } },
    getElementById: function(id) { return __frames.filter(function(f) { return f.id === id; })[0] || null; },
    createElement: function(tag) { var a = {}, f = { tag: tag, style: {}, contentWindow: { JSON: JSON, HTMLElement: function() {}, performance: { now: function() { return 7; } },
        requestAnimationFrame: 'native', cancelAnimationFrame: 'native', cleared: [], setTimeout: function(g, ms) { g(); return ms; },
        clearTimeout: function(i) { this.cleared.push(i); } },
        setAttribute: function(k, v) { a[k] = String(v); }, getAttribute: function(k) { return k in a ? a[k] : null; },
        remove: function() { __frames = __frames.filter(function(x) { return x !== f; }); } };
        Object.defineProperty(f, 'contentDocument', { get: function() { return __noDoc ? null : __frameDoc; } }); return f; },
    querySelector: function(q) { return String(q).indexOf('now-playing-widget]') >= 0 ? __widget : null; } };
function __doc(status) { return { timeSyncedStatus: status, section: [
    { startMs: 0, text: { sentence: { startMs: 0, text: 'Hello there', highlight: [{ startMs: 0, numChars: 5 }, { startMs: 400, numChars: 6 }] } } },
    { startMs: 900, text: { sentence: { startMs: 900, text: 'ok', highlight: [] } } }] }; }
"""#

private func loaderPageScript() {
    for (name, js) in [("加载", L.loadJS), ("拆除", L.unloadJS)] {
        expectEqual(js.contains("\"") || js.contains("\\"), false, "转录\(name) JS: 没有双引号和反斜杠")
        expectEqual(["fetch(", "XMLHttpRequest", "accessToken", "cookie", "fetchQuery", "playerAPI.play", ".pause("].filter { js.contains($0) }, [],
                    "转录\(name) JS: 不发请求,不碰登录信息,不碰播放")
    }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let content = (try? String(contentsOf: root.appendingPathComponent("browser-extension/firefox/content-spotify.js"), encoding: .utf8)) ?? ""
    // 同一串步骤,注入脚本(Safari 直接跑)和扩展命令各走一遍,每一步的回答必须一样。
    func run(_ load: String, _ unload: String, visible: String) -> [String] {
        guard let ctx = JSContext() else { return ["没有 JSContext"] }
        ctx.evaluateScript(loadPage)
        ctx.evaluateScript(content)
        ctx.evaluateScript(visible)
        var out: [String] = []
        func step(_ setup: String = "") { out.append((ctx.evaluateScript(setup), ctx.evaluateScript(load)?.toString() ?? "nil").1) }
        func note(_ js: String) { out.append(ctx.evaluateScript(js)?.toString() ?? "nil") }
        let transcript = "__q(['transcriptV2', { episodeUri: __uri }], __doc(1), 'success')"
        step()
        note("[__frames.length, __frames[0].tag, __frames[0].src, __frames[0].tabIndex, __frames[0].getAttribute('aria-hidden'), __frames[0].getAttribute('inert') === '', typeof __frames[0].contentWindow.HTMLElement.prototype.focus].join(' ')")
        note("__frames[0].style.cssText + '|' + __timers.map(function(t) { return t.ms; }).join()")
        step(); note("__clicks")
        step("__tab = __makeTab(null);"); note("__clicks")
        step("__now += 1000;"); note("__clicks")
        step("__now += 4000;"); note("__clicks")
        step("__now += 9000; __frameQueries = [__q(['transcriptV2', { episodeUri: __uri }], undefined, 'pending')];"); note("__clicks")
        step("__frameQueries = [__q(['transcriptV2', { episodeUri: 'spotify:episode:x' }], __doc(1), 'success'), \(transcript)];"); note("__frames.length")
        step("__mainQueries = [];")
        step("__frameQueries.push(__q(['useEpisodeOrChapter', __uri], { uri: __uri, duration: { milliseconds: 60000 } }));"); note("__frames.length")
        step("__useLen(); __frameQueries = [];")
        step("__frameQueries = [__q(['transcriptV2', { episodeUri: __uri }], undefined, 'error')];"); note("__frames.length")
        step("__frameQueries = []; __tab = __makeTab('true'); __h1 = true;"); step()
        step("__now += 15000;"); step("__now += 1;"); note("__frames.length + ' ' + __clicks")
        step(); step("__noDoc = true;"); note("__frames.length")
        step("__noDoc = false;"); step("__uri = 'spotify:episode:2222222222222222222222'; __useLen();")
        note("__frames.length + ' ' + __frames[0].src")
        step("__paused = true;"); note("__frames.length")
        step("__paused = false;"); step("__uri = 'spotify:track:1';"); note("__frames.length")
        step("__uri = 'spotify:episode:1111111111111111111111'; __useLen();")
        note(unload); note(unload); note("__frames.length")
        step(); note("__timers[__timers.length - 1].f(); __frames.length")
        return out
    }
    let text = "spotify:episode:1111111111111111111111\u{1f}1\u{1f}60000\u{1e}0\u{1f}Hello there\u{1f}0,5;b4,6\u{1e}p0\u{1f}ok\u{1f}"
    let want = ["LOADING", "1 iframe /episode/1111111111111111111111 -1 true true function", L.frameStyle + "|\(L.selfRemoveMs)",
                "LOADING", "0", "LOADING", "1", "LOADING", "1", "LOADING", "2", "LOADING", "2",
                text, "0",
                "LOADING", text, "0",
                "LOADING", "FAILED", "0",
                "LOADING", "LOADING", "LOADING", "FAILED", "0 2",
                "LOADING", "FAILED", "0",
                "LOADING", "LOADING", "1 /episode/2222222222222222222222",
                "NOTFOUND", "0", "LOADING", "NOTFOUND", "0",
                "LOADING", "NOTFOUND", "NOTFOUND", "0", "LOADING", "0"]
    let app = run(L.loadJS, L.unloadJS, visible: "")
    expectEqual(app, want, "转录加载 JS: 建(不抢焦点)、等、点、隔 4 秒补点、下载中不再点、拿到就拆,没有「转录」/ 出错 / 打不开 / 换集 / 暂停 / 换成歌都拆")
    expectEqual(run("spotifyTranscriptLoad()", "spotifyTranscriptUnload()", visible: ""), app, "转录加载 扩展: 每一步都跟页面脚本一样")
    expectEqual(E.parseTranscript(text)?.isSynced, true, "转录加载 JS: 交出来的是可用的文字稿")
    if let ctx = JSContext() {
        ctx.evaluateScript(loadPage)
        ctx.evaluateScript(L.loadJS)
        let frames = ctx.evaluateScript("""
            var fw = __frames[0].contentWindow, got = null; var id = fw.requestAnimationFrame(function(t) { got = t; }); fw.cancelAnimationFrame(5);
            [got, id, fw.cleared.join()].join()
            """)?.toString()
        expectEqual(frames, "7,16,5", "转录加载 JS: 内嵌页的动画帧换成定时器,页面不在屏上也画得出来")
    }
}

private func loaderWiring() {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func code(_ path: String) -> String {
        strippingCommentLines((try? String(contentsOfFile: sources.appendingPathComponent(path).path, encoding: .utf8)) ?? "")
    }
    let client = code("LyrimuseCore/Local/MediaControlClient.swift"), probe = code("LyrimuseCore/Local/SpotifyWebEpisodeProbe.swift")
    expectEqual(sourceHas(client, "} else if episode.webBundleID != nil {\nSpotifyWebTranscriptLoader.shared.stop()"), true,
                "转录加载 接线: 暂停、已有文字稿、对不上时拆掉")
    expectEqual(sourceHas(sourceBody("func pullTranscript(for", in: probe), "SpotifyWebTranscriptLoader.shared.want("), true,
                "转录加载 接线: 主页面读过几次没有才去加载")
    expectEqual(sourceHas(code("lyrimuse/AppDelegate.swift"), "PositionAudience.start()\nLyricsAudience.start()"), true, "转录加载 接线: 启动时报有没有界面在看")
    let window = code("lyrimuse/UI/LyricsWindowView.swift")
    expectEqual(sourceHas(sourceBody("private func openTranscriptEpisode(", in: window), "ApplePodcastTranscripts.requestAgain()\nSpotifyReveal.open(link)"), true,
                "转录按钮 接线: 点了就重新找一次文字稿,再打开单集页")
    let desktop = SpotifyEpisodes.Episode(id: "abc", title: "T", show: "S")
    let web = SpotifyEpisodes.Episode(id: "abc", title: "T", show: "S", webBundleID: "com.apple.Safari")
    let unknown = SpotifyEpisodes.Episode(id: "", title: "T", show: "S")
    expectEqual([desktop, web, unknown].map { $0.desktopLink?.absoluteString }, ["spotify:episode:abc", nil, nil],
                "转录按钮: 只有桌面版、知道 id 的单集给")
}
