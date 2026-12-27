import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

// 「在某个浏览器里,找到匹配某个域名的标签页,在它上面跑一段 JS,把返回值拿回来」。
//
// 事件由 `AppleEventBrowser` 按进程号发,浏览器没在跑或中途退出都不会把它重新启动(02 章决策 424);扫描次序和单枚标签页
// 出错怎么办见 `BrowserTabScan.first`。
//
//  * **单条事件的超时不能省**:没有它时"浏览器不回"会一直等到整件事的时限用完。
//  * **暂停的标签页排在后面**:JS 在视频暂停时给结果加 `PAUSED:` 前缀,这里把它记成备选、接着找在播的那一页,
//    都找完了才交回备选(去掉前缀)。开着好几个 YouTube Music 标签页时,排在前面的那页常常是暂停着、放着别的歌的,
//    拿它的读数判广告、补专辑名、复核跳过都会错。扩展的命令同一套规则。
//    只剩暂停页时交回的备选不一定就是正在出声的那一页(普通 www.youtube.com 视频在放、YouTube Music 页暂停着),
//    所以 YouTube Music 的探针和网页版控制在 JS 里先核对页面标题(`YouTubeMusicAdProbe.titleGuardJS`),快照在放时广告探针
//    让暂停页只回一个认不出的 `STALE`(02 章决策 150)。
//
// 调用方给的 JS 里不用双引号、反斜杠:Arc 按 JSON 编码交回结果,少一层转义少一处出错;各探针的 selftest 都钉着。
public enum BrowserTabProbeScript {
    /// 把一段要读页面自己的 JS 属性的 JS 包成两种执行环境下都读得到的样子,返回整段 IIFE。
    ///
    /// Safari 的 `do JavaScript` 跑在页面主环境;Chromium 系的 `execute javascript` 跑在 AppleScript 专用的隔离环境:
    /// DOM 共用,页面挂在元素上的 JS 属性(Polymer 组件的 `data`、React 的 `__reactFiber…`、播放器元素的
    /// `getPlayerResponse`)在那里一律是 undefined。见 02 章决策 285、286。
    ///
    /// - Parameter core: JS 函数表达式(`function(){ … return 字符串; }`),在看得见页面属性的环境里调用它拿结果。
    /// - Parameter pageVisible: JS 表达式,当前环境已经看得见页面属性(或者根本用不着注入)时为真:这时直接调 `core`,
    ///   不往页面里插任何东西,Safari 走的就是这一条。
    ///
    /// 看不见时按顺序试三条路,结果都经 `<html>` 的 `pageWorldAttribute` 属性带回来、读完就删:
    /// 1. 这一页之前装过应答器(第 3 条)就发 `pageWorldEvent` 事件:事件同步派给主环境里的监听,它按
    ///    `pageWorldRequestAttribute` 里的编号(`core` 源码的散列)调对应的函数。
    /// 2. 把 `core` 的源码(`Function.prototype.toString`)放进内联 `<script>` 插进页面再立刻移除,内联脚本同步跑在主环境。
    ///    要过页面 CSP 的两道:脚本 nonce(抄页面已有脚本的 `nonce`)和 Trusted Types(建一个原样放行的策略
    ///    `lyrimuse-page-world`,建过就复用)。YouTube Music 走这一条。
    /// 3. 内联脚本没跑(页面 CSP 不放内联、也没有 nonce 可抄,如 Spotify)时,用 `blob:` 地址的外链脚本把 `core` 和事件监听
    ///    装进主环境。外链脚本异步执行,这一次读不到,下一次走第 1 条;每一页每个编号只装一次(记在隔离环境的 `window` 上)。
    /// 都没拿到回 `NOTFOUND`,跟读不到一样。`core` 和 `pageVisible` 同样不许有双引号和反斜杠;`core` 要拿得到页面属性
    /// 就别带每次不同的参数,不然每次都是新编号、第 1 条永远命中不了。
    public static func inPageWorld(core: String, pageVisible: String) -> String {
        [
            "(function(){",
            "var core = \(core);",
            "if (\(pageVisible)) return core();",
            "var de = document.documentElement, key = '\(pageWorldAttribute)', req = '\(pageWorldRequestAttribute)', evt = '\(pageWorldEvent)', out = null;",
            "var src = String(core), id = 5381;",
            "for (var i = 0; i < src.length; i++) id = ((id * 33) ^ src.charCodeAt(i)) >>> 0;",
            "id = 'c' + id.toString(36);",
            "var tried = window.lyrimusePageWorldInstalls || (window.lyrimusePageWorldInstalls = {});",
            "de.removeAttribute(key);",
            "if (tried[id]) { de.setAttribute(req, id); try { document.dispatchEvent(new CustomEvent(evt)); } catch (e) {} de.removeAttribute(req); out = de.getAttribute(key); }",
            "var tt = window.trustedTypes, pol = null;",
            "try { if (tt && tt.createPolicy) { pol = window.lyrimusePageWorldPolicy || (window.lyrimusePageWorldPolicy = tt.createPolicy('lyrimuse-page-world', { createScript: function(x){ return x; }, createScriptURL: function(x){ return x; } })); } } catch (e) {}",
            "if (out === null) { try {",
            "var run = 'try { document.documentElement.setAttribute(' + JSON.stringify(key) + ', String((' + src + ')())); } catch (e) {}';",
            "var s = document.createElement('script');",
            "var n = document.querySelector('script[nonce]');",
            "if (n && n.nonce) s.nonce = n.nonce;",
            "s.textContent = pol ? pol.createScript(run) : run;",
            "(document.head || de).appendChild(s);",
            "s.remove();",
            "out = de.getAttribute(key);",
            "} catch (e) {} }",
            "if (out === null && !tried[id]) { tried[id] = true; try {",
            "var inst = '(function(){ var w = window, reg = w.lyrimusePageWorldReaders || (w.lyrimusePageWorldReaders = Object.create(null)); reg[' + JSON.stringify(id) + '] = (' + src + ');'",
            " + ' if (w.lyrimusePageWorldListening) return; w.lyrimusePageWorldListening = true;'",
            " + ' document.addEventListener(' + JSON.stringify(evt) + ', function(){ var d = document.documentElement, f = reg[d.getAttribute(' + JSON.stringify(req) + ')];'",
            " + ' if (f) { try { d.setAttribute(' + JSON.stringify(key) + ', String(f())); } catch (e) {} } }); })();';",
            "var u = URL.createObjectURL(new Blob([inst], { type: 'text/javascript' }));",
            "var b = document.createElement('script');",
            "b.onload = b.onerror = function(){ b.remove(); URL.revokeObjectURL(u); };",
            "b.src = pol ? pol.createScriptURL(u) : u;",
            "(document.head || de).appendChild(b);",
            "} catch (e) {} }",
            "de.removeAttribute(key);",
            "return out === null ? 'NOTFOUND' : out;",
            "})()",
        ].joined()
    }

    /// `inPageWorld` 从主环境带结果回来用的 `<html>` 属性名,读完就删。
    public static let pageWorldAttribute = "data-lyrimuse-page-world"
    /// `inPageWorld` 第 1 条路告诉主环境应答器要调哪个函数(编号)的 `<html>` 属性名,发完事件就删。
    public static let pageWorldRequestAttribute = "data-lyrimuse-page-world-request"
    /// `inPageWorld` 第 1 条路发给主环境应答器的事件名。
    public static let pageWorldEvent = "lyrimuse-page-world"

    /// 浏览器交回的 JS 结果还原成 JS 返回的那个字符串。
    ///
    /// Arc 的 `execute javascript` 把返回值按 JSON 编码交回:字符串外面一对双引号,里面的 `"` `\` 换行、控制字符(队列的
    /// 字段 / 记录分隔符 US、RS)、`<`、U+2028 / U+2029 都写成转义;Chrome / Edge / Brave 和 Safari 交回原样的字符串。
    /// 整段是一个合法的 JSON 字符串就解开,否则原样返回。只对 `encodesResultsAsJSON` 的浏览器用:别的浏览器交回的原样
    /// 字符串整段包在引号里(标题 `"Heroes"`)也是合法 JSON,解开会剥掉页面上本来就有的引号。见 02 章决策 291、303。
    public static func decodedOutput(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\""),
              let decoded = try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed]) as? String
        else { return raw }
        return decoded
    }

    /// 这个浏览器的 `execute javascript` 是否把返回值按 JSON 编码交回(Arc 一系)。
    public static func encodesResultsAsJSON(bundleID: String) -> Bool {
        bundleID.hasPrefix("company.thebrowser.")
    }

    /// 按浏览器还原 JS 交回的字符串:按 JSON 编码交回的那一系解开,别的原样返回。
    public static func decodedOutput(_ raw: String, bundleID: String) -> String {
        encodesResultsAsJSON(bundleID: bundleID) ? decodedOutput(raw) : raw
    }

    /// 找了一圈的结果。
    public enum Answer: Equatable, Sendable {
        /// 有一页交回了结果(暂停页的已去掉前缀)。
        case found(String)
        /// 对得上网址的每一页都回了,都没有;或者根本没有这样的标签页。
        case notFound
        /// 有标签页到点没回,不知道有没有。
        case unanswered

        /// 不分「没有」和「没回」的那几处用。
        public var text: String { if case .found(let s) = self { return s } else { return "NOTFOUND" } }
    }

    /// 按上面的次序在这个浏览器的每一份里找标签页、跑 JS,交回原样的结果。
    ///
    /// 暂停页的 `PAUSED:` 前缀两种形状都认:原样的,和 Arc 包在 JSON 引号里的(`"PAUSED:…"`,去掉前缀后仍包着引号,
    /// 由 `run` 统一解开)。
    ///
    /// - Parameter hostMarker: 标签页 URL 要包含的域名片段(如 `music.youtube.com`)。
    /// - Parameter js: 要执行的 JS(不许含双引号,见类头注)。
    /// - Parameter eventTimeoutSeconds: 单条事件的超时秒数。
    public static func scan(_ copies: [any BrowserTabDriving], hostMarker: String, js: String, eventTimeoutSeconds: Int) throws -> Answer {
        var fallback: String?
        var timedOut = false
        let hit: String? = try BrowserCopies.first(copies, orHeld: { fallback }) { browser in
            try BrowserTabScan.first(browser, urlContains: hostMarker, onTimeout: { timedOut = true }) { window, tab in
                let r = try browser.execute(js, in: tab, of: window, timeout: TimeInterval(eventTimeoutSeconds))
                if r.contains("NOTFOUND") { return nil }
                if r.hasPrefix("PAUSED:") {
                    fallback = fallback ?? String(r.dropFirst(7))
                    return nil
                }
                if r.hasPrefix("\"PAUSED:") {
                    fallback = fallback ?? "\"" + r.dropFirst(8)
                    return nil
                }
                return r
            }
        }
        return hit.map(Answer.found) ?? (timedOut ? .unanswered : .notFound)
    }

    /// 跑一次,返回 JS 交回的字符串(Arc 的 JSON 编码已解开,见 `decodedOutput`)。浏览器没在跑、中途退出、没有授权、超过
    /// `processTimeout` 一律 nil,由调用方按 fail-closed 处理。同步阻塞,别在主线程上调。
    public static func run(
        bundleID: String, family: BrowserAutomationPermission.Family,
        hostMarker: String, js: String, eventTimeoutSeconds: Int, processTimeout: TimeInterval
    ) -> String? {
        ask(bundleID: bundleID, family: family, hostMarker: hostMarker, js: js, eventTimeoutSeconds: eventTimeoutSeconds,
            processTimeout: processTimeout)?.text
    }

    /// 同 `run`,分得清「没有」和「没回」。
    public static func ask(
        bundleID: String, family: BrowserAutomationPermission.Family,
        hostMarker: String, js: String, eventTimeoutSeconds: Int, processTimeout: TimeInterval
    ) -> Answer? {
        let copies = AppleEventBrowser.copies(bundleID: bundleID, family: family, timeLimit: processTimeout)
        guard !copies.isEmpty,
              let out = try? scan(copies, hostMarker: hostMarker, js: js, eventTimeoutSeconds: eventTimeoutSeconds) else { return nil }
        if case .found(let raw) = out { return .found(decodedOutput(raw, bundleID: bundleID)) }
        return out
    }
}
