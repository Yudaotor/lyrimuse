import AppKit
import Foundation
import os
import LyrimuseCoreBase
import LyrimuseCoreLyrics

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "spotifyepisode")

/// Spotify 网页版有一类文字稿要在单集页点「转录」页面才下载。这里替用户点:在正在放的那一页里放一个看不见的单集页(同源 iframe),
/// 等它自己把文字稿下载好,从它的查询缓存里读出来,拿到就拆掉。请求全是页面自己发的,这里不向 Spotify 要、不碰登录信息。
///
/// 内嵌页要把整个网页播放器再启动一遍,所以只在用得上时开:正在放、还没有文字稿(`want` 每拍续一次),而且有歌词界面看得见、
/// 没锁屏。哪一条没了当场拆。一集只试一次,加起来最多 `limitSecs`,到点放弃。App 半路退出的由页面自己的定时器拆。
///
/// 浏览器那一头每问一次走一步(`loadJS`,扩展里是 `spotifyTranscriptLoad`),问的间隔见 `delay`。见 02 章决策 422。
public final class SpotifyWebTranscriptLoader: @unchecked Sendable {
    public static let shared = SpotifyWebTranscriptLoader()

    /// 正在放这一集的那个浏览器。
    public struct Browser: Equatable, Sendable {
        public let bundleID: String
        public let family: BrowserAutomationPermission.Family?

        public init(bundleID: String, family: BrowserAutomationPermission.Family?) {
            self.bundleID = bundleID
            self.family = family
        }
    }

    public enum Command: Equatable, Sendable { case load, unload }

    /// 页面走完一步说了什么。
    public enum Answer: Equatable, Sendable {
        /// 没读到:页面不在了,或者 Chromium 系头一次只装上读取脚本。
        case nothing
        case loading
        /// 这一集没有「转录」、下载出错,或者内嵌页打不开。
        case failed
        case transcript(SpotifyWebEpisodeProbe.Transcript)
    }

    /// 一集加起来最多试这么久。电脑忙的时候内嵌页几十秒才起得来。
    public static let limitSecs: TimeInterval = 180
    /// `want` 隔这么久没再来就当不需要了(在放时一拍两秒)。
    static let leaseSecs: TimeInterval = 6
    /// 连着这么多次没读到就放弃。
    static let maxMisses = 5
    static let remembered = 32

    private struct Load {
        let episode: SpotifyEpisodes.Episode
        let browser: Browser
        let startedAt: Date
        var wantedAt: Date
        var steps = 0
        var misses = 0
        var episodeID: String { episode.id }
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "lyrimuse.spotify-transcript-loader", qos: .utility)
    private let run: @Sendable (Command, Browser) -> String?
    private let deliver: @Sendable (SpotifyWebEpisodeProbe.Transcript, SpotifyEpisodes.Episode) -> Void
    private let isLocked: @Sendable () -> Bool
    private let schedules: Bool
    private var load: Load?
    private var watched = false
    /// 试过的几集:有结论的不再试,中途被打断的记着用掉了多少时间。
    private var finished: [String] = []
    private var spent: [String: TimeInterval] = [:]

    private convenience init() {
        self.init(run: Self.runInBrowser, deliver: { SpotifyWebEpisodeProbe.shared.received($0, for: $1) },
                  isLocked: { ScreenLockState.shared.isLocked })
    }

    /// 单测自己带浏览器和时钟:`schedules` 为假时不排定时,由测试调 `step`。
    init(run: @escaping @Sendable (Command, Browser) -> String?, deliver: @escaping @Sendable (SpotifyWebEpisodeProbe.Transcript, SpotifyEpisodes.Episode) -> Void,
         isLocked: @escaping @Sendable () -> Bool, schedules: Bool = true) {
        self.run = run
        self.deliver = deliver
        self.isLocked = isLocked
        self.schedules = schedules
    }

    /// 有没有歌词界面看得见,由 App 报进来(`LyricsAudience`)。
    public func setWatched(_ value: Bool) {
        lock.lock()
        watched = value
        lock.unlock()
        if !value { stop() }
    }

    /// 正在放这一集、还缺文字稿:每拍调一次。返回 true = 正在加载,调用方不用再去读主页面。
    @discardableResult
    func want(_ episode: SpotifyEpisodes.Episode, browser: Browser, now: Date = Date()) -> Bool {
        let episodeID = episode.id
        let locked = isLocked()
        lock.lock()
        if load?.episodeID == episodeID, load?.browser == browser {
            load?.wantedAt = now
            lock.unlock()
            return true
        }
        let replaced = load
        load = nil
        let start = watched && !locked && !episodeID.isEmpty && !finished.contains(episodeID)
        if start { load = Load(episode: episode, browser: browser, startedAt: now, wantedAt: now) }
        if let replaced { spend(replaced, until: now) }
        lock.unlock()
        if let replaced { unload(replaced.browser) }
        if start {
            logger.notice("spotify web: loading the transcript in a hidden episode page episode=\(episodeID, privacy: .public) browser=\(browser.bundleID, privacy: .public)")
            schedule(after: 0)
        }
        return start
    }

    /// 不需要了(暂停、换了东西放、已经有文字稿、没有界面在看):拆掉内嵌页。没在加载时什么也不做。
    func stop(now: Date = Date()) {
        lock.lock()
        let stopped = load
        load = nil
        if let stopped { spend(stopped, until: now) }
        lock.unlock()
        guard let stopped else { return }
        logger.notice("spotify web: hidden episode page dropped, no longer needed episode=\(stopped.episodeID, privacy: .public)")
        unload(stopped.browser)
    }

    /// 走一步。返回隔多久走下一步;nil = 到此为止。
    @discardableResult
    func step(now: Date = Date()) -> TimeInterval? {
        lock.lock()
        guard let current = load else {
            lock.unlock()
            return nil
        }
        let used = (spent[current.episodeID] ?? 0) + now.timeIntervalSince(current.startedAt)
        lock.unlock()
        if now.timeIntervalSince(current.wantedAt) > Self.leaseSecs || isLocked() {
            stop(now: now)
            return nil
        }
        guard used < Self.limitSecs else {
            finish(current, "timed out")
            return nil
        }
        let answer = Self.answer(run(.load, current.browser), episodeID: current.episodeID)
        lock.lock()
        // 走这一步的时候已经喊停或换了一集:那边排的拆除在这一步后面跑。
        guard load?.episodeID == current.episodeID, load?.startedAt == current.startedAt else {
            lock.unlock()
            return nil
        }
        load?.steps += 1
        load?.misses = answer == .nothing ? current.misses + 1 : 0
        lock.unlock()
        switch answer {
        case .transcript(let transcript):
            finish(current, "loaded")
            deliver(transcript, current.episode)
            return nil
        case .failed:
            finish(current, "no transcript")
            return nil
        case .nothing where current.misses + 1 >= Self.maxMisses:
            finish(current, "page gone")
            return nil
        case .nothing, .loading:
            return Self.delay(afterSteps: current.steps + 1)
        }
    }

    /// 页面交回的那一串说了什么。
    static func answer(_ raw: String?, episodeID: String) -> Answer {
        guard let raw = raw?.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n")), !raw.isEmpty, !raw.hasPrefix("NOTFOUND") else { return .nothing }
        if raw == loadingMark { return .loading }
        guard let transcript = SpotifyWebEpisodeProbe.parseTranscript(raw) else { return .failed }
        return transcript.episodeID == episodeID ? .transcript(transcript) : .nothing
    }

    /// 头一步只建内嵌页(Chromium 系连建都没建,只装上脚本),很快接一次;之后两秒一次,二十秒还没好的放慢。
    static func delay(afterSteps n: Int) -> TimeInterval { n <= 1 ? 0.5 : n <= 10 ? 2 : 5 }

    private func schedule(after delay: TimeInterval) {
        guard schedules else { return }
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let next = self.step() else { return }
            self.schedule(after: next)
        }
    }

    /// 有结论了:这一集不再试。页面读到结论时自己已经拆了,超时的在这里拆。
    private func finish(_ current: Load, _ why: String) {
        lock.lock()
        if load?.episodeID == current.episodeID { load = nil }
        spent[current.episodeID] = nil
        finished.append(current.episodeID)
        if finished.count > Self.remembered { finished.removeFirst() }
        lock.unlock()
        logger.notice("spotify web: hidden episode page done result=\(why, privacy: .public) episode=\(current.episodeID, privacy: .public) steps=\(current.steps + 1) seconds=\(Date().timeIntervalSince(current.startedAt), format: .fixed(precision: 1), privacy: .public)")
        if why != "loaded" { unload(current.browser) }
    }

    /// 在锁里调。
    private func spend(_ stopped: Load, until now: Date) {
        if spent.count >= Self.remembered { spent.removeAll() }
        spent[stopped.episodeID, default: 0] += max(now.timeIntervalSince(stopped.startedAt), 0)
    }

    private func unload(_ browser: Browser) {
        guard schedules else {
            _ = run(.unload, browser)
            return
        }
        queue.async { [run] in _ = run(.unload, browser) }
    }

    private static func runInBrowser(_ command: Command, _ browser: Browser) -> String? {
        // 浏览器已经退出时不问:AppleScript 一开口会把它重新打开。
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).isEmpty else { return nil }
        return SpotifyWebEpisodeProbe.read(host: browser.bundleID, family: browser.family, js: command == .load ? loadJS : unloadJS,
                                           action: command == .load ? "spotifyTranscriptLoad" : "spotifyTranscriptUnload",
                                           label: "spotify-transcript-load")
    }

    // MARK: - 页面脚本

    static let loadingMark = "LOADING"
    public static let frameID = "lyrimuse-transcript"

    /// 走一步:没有内嵌页就建(单集从播放器此刻的状态取);有就看它的查询缓存里文字稿到了没有,到了交出来并拆掉,没到就点「转录」。
    /// 回 `LOADING`、`FAILED`、跟 `SpotifyWebEpisodeProbe.transcriptJS` 一样的那一串,或 `NOTFOUND`(没在放单集,有内嵌页也拆掉)。
    /// 不许有双引号和反斜杠(见 `BrowserTabProbeScript`)。
    ///
    /// 建的那一下要当场把内嵌页的 `requestAnimationFrame` 换成 `setTimeout`:页面不在屏上时浏览器不给动画帧,网页播放器等着它才画得出来,
    /// 就一直停在空白。同源页的第一次跳转沿用这个 window,所以换得上。
    /// `inert` 和换掉 `focus` 都不能省:网页播放器一打开就把焦点放到自己的主区域,会把用户正在外层搜索框里打的字打断,只靠 `inert` 挡不全。
    public static let loadJS = BrowserTabProbeScript.inPageWorld(
        core: [
            "function(){", SpotifyWebEpisodeProbe.findJS, SpotifyWebEpisodeProbe.encodeJS,
            "var box = document.getElementById('\(frameID)'), now = Date.now();",
            "var drop = function(r){ if (box) box.remove(); return r; };",
            "if (uri.indexOf('spotify:episode:') !== 0 || st.isPaused) return drop('NOTFOUND');",
            "if (box && box.getAttribute('data-episode') !== uri) { box.remove(); box = null; }",
            "if (!box) { box = document.createElement('iframe'); box.id = '\(frameID)';",
            " box.setAttribute('data-episode', uri); box.setAttribute('aria-hidden', 'true'); box.setAttribute('inert', ''); box.tabIndex = -1;",
            " box.style.cssText = '\(frameStyle)';",
            " box.src = '/episode/' + uri.slice(16); document.body.appendChild(box);",
            " try { var fw = box.contentWindow;",
            "  fw.requestAnimationFrame = function(cb){ return fw.setTimeout(function(){ cb(fw.performance.now()); }, 16); };",
            "  fw.cancelAnimationFrame = function(i){ fw.clearTimeout(i); }; fw.HTMLElement.prototype.focus = function(){}; } catch (e) {}",
            " var mine = box; setTimeout(function(){ mine.remove(); }, \(selfRemoveMs));",
            " return '\(loadingMark)'; }",
            "var d = null; try { d = box.contentDocument; } catch (e) {}",
            "if (!d) return drop('FAILED');",
            "var spots = ['[data-testid=now-playing-widget]', '[data-testid=now-playing-bar]', '[data-testid=transcript-tab]', 'main', '#main'], cache = null;",
            "for (var n = 0; n < spots.length && !cache; n++) { var el = d.querySelector(spots[n]);",
            " var key = el ? Object.keys(el).filter(function(k){ return k.indexOf('__reactFiber') === 0 || k.indexOf('__reactContainer') === 0; })[0] : null;",
            " for (var x = key ? el[key] : null; x && !cache; x = x.return) { var p = x.memoizedProps;",
            "  if (p && p.client && typeof p.client.getQueryCache === 'function') cache = p.client.getQueryCache(); } }",
            "var got = null, asked = false, broke = false;",
            "(cache ? cache.getAll() : []).forEach(function(q){ var k = q.queryKey, v = q.state ? q.state.data : null;",
            " if (!k) return;",
            " if (!len && k[0] === 'useEpisodeOrChapter' && v && v.uri === uri && v.duration && v.duration.milliseconds > 0) len = String(v.duration.milliseconds);",
            " if (k[0] !== 'transcriptV2' || !k[1] || k[1].episodeUri !== uri) return;",
            " asked = true; if (q.state && q.state.status === 'error') broke = true;",
            " if (v && v.section && (!got || v.section.length > got.section.length)) got = v; });",
            "if (got) return drop((len && encode(got)) || 'FAILED');",
            "if (broke) return drop('FAILED');",
            "if (asked) return '\(loadingMark)';",
            "var tab = d.querySelector('[data-testid=transcript-tab]');",
            "if (tab && tab.getAttribute('aria-disabled') !== 'true') {",
            " if (now - Number(box.getAttribute('data-clicked')) > \(clickAgainMs)) { box.setAttribute('data-clicked', String(now)); tab.click(); }",
            " return '\(loadingMark)'; }",
            "if (d.querySelector('main h1')) { var seen = Number(box.getAttribute('data-seen'));",
            " if (!seen) box.setAttribute('data-seen', String(now)); else if (now - seen > \(noTabMs)) return drop('FAILED'); }",
            "return '\(loadingMark)';",
            "}",
        ].joined(),
        pageVisible: SpotifyWebAdProbe.pageWorldVisibleJS)

    /// 拆掉内嵌页。一律回 `NOTFOUND`,好让挑标签页那段脚本把每一页都走到。
    public static let unloadJS = "(function(){ var box = document.getElementById('\(frameID)'); if (box) box.remove(); return 'NOTFOUND'; })()"

    /// 移到屏外而不是 `display:none`:要有尺寸,页面才会画出「转录」。
    static let frameStyle = "position:fixed;left:-3000px;top:0;width:1200px;height:900px;border:0;visibility:hidden;pointer-events:none"
    /// 点过「转录」这么久还没开始下载就再点一次。
    static let clickAgainMs = 4000
    /// 单集页画出来这么久还没有「转录」,就是没有文字稿。
    static let noTabMs = 15000
    static let selfRemoveMs = 200_000
}
