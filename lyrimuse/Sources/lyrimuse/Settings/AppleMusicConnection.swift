import AppKit
import Foundation
import LyrimuseCore
import os
import SwiftUI
import WebKit

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "apple-music-connection")

/// Apple Music 官方歌词源(lyrimuse-engine/applemusic.go)的连接状态与登录流程。
///
/// Apple 的歌词端点(`/songs/{id}/lyrics`、`/syllable-lyrics`)只认订阅用户的 `media-user-token`,没有它
/// 一律回 404。这个令牌没有第二条路可拿:MusicKit 框架要付费开发者证书才能签的 entitlement(自签名强签会被
/// amfid 直接杀掉),本机 Music.app 也提取不到。所以做的是「去浏览器复制 cookie」那套手工流程的自动化版本:
/// **在 App 内嵌的 WebView 里打开 Apple 自己的登录页**,登录和授权全由 Apple 的页面完成,我们只在 cookie
/// store 里取结果。不走 MusicKit JS 的 `authorize()`:要 developer token,且在嵌入式 WebView 里认证不稳。
/// 取舍的完整依据见 09 章「Apple Music 连接」。
///
/// 令牌寿命:Apple 固定 6 个月且**不发可续期令牌**,到期只能重登一次。所以除了"连没连"还要记住到期时刻,
/// 接近到期时提前提示;引擎带着令牌被拒过(`rejected_at`)时同样提示,不等用户发现歌词悄悄少了一源。
@MainActor
public final class AppleMusicConnection: ObservableObject {
    public static let shared = AppleMusicConnection()

    /// 跟引擎侧 applemusicUserTokenPath() 指的是同一个文件,两边都写死这个名字。文件只记店面和时间,
    /// 令牌本身在钥匙串的保险箱里(Core `CredentialVault`)。
    private static let tokenURL = LyrimusePaths.configFile("lyrimuse-applemusic-token.json")
    /// 引擎对这份令牌的观察(问到的店面、被拒),只读;见 AppleMusicTokenFile.parse。
    private static let engineStatusURL = LyrimusePaths.configFile(AppleMusicTokenFile.engineStatusFileName)

    /// 剩这么多时间就开始提示"该重连了"。
    private static let renewNoticeWindow: TimeInterval = 14 * 24 * 3600

    public enum State: Equatable {
        case disconnected
        /// savedAt 是拿到令牌的时刻。storefront 可能是空串 —— 登录时没等到 itua cookie。这**不是**未连接:
        /// 引擎首次取词时会问 /v1/me/storefront 拿权威值,记在它的状态文件里,`refresh` 合起来读。别在这里退 "us":猜一个区会让取词
        /// 端点全线 404,见 applemusic.go 的注释。
        case connected(savedAt: Date, storefront: String)
    }

    @Published public private(set) var state: State = .disconnected
    /// 引擎带着当前这份令牌被 Apple 拒过(过期或被吊销)。
    @Published public private(set) var isRejected = false
    /// 登录窗口开着(或正在清理旧登录态、准备打开)时为 true —— 按钮据此显示"登录中…"并禁用,避免开出两个窗口。
    @Published public private(set) var isConnecting = false

    private var tokenInfo: AppleMusicTokenFile.Info?
    private var loginWindow: AppleMusicLoginWindowController?

    private init() { refresh() }

    /// 重新读盘。连接成功、断开、以及设置页每次出现时都调一次。
    public func refresh() {
        Self.moveFileTokenIntoVault()
        let fileDate = FileIO.modificationDate(Self.tokenURL)
        let vaultToken = CredentialVaultStore.shared.load()?[CredentialVault.mediaUserTokenKey] as? String
        guard let data = FileIO.read(Self.tokenURL),
              let info = AppleMusicTokenFile.parse(data, fileDate: fileDate ?? Date(),
                                                   engineStatus: FileIO.read(Self.engineStatusURL), vaultToken: vaultToken)
        else {
            tokenInfo = nil
            isRejected = false
            state = .disconnected
            return
        }
        tokenInfo = info
        isRejected = info.rejected
        state = .connected(savedAt: info.savedAt, storefront: info.storefront)
    }

    /// 旧版本写在文件里的令牌挪进保险箱,文件里删掉令牌、别的字段原样。保险箱写不进去就留在文件里,下次再试。
    private static func moveFileTokenIntoVault() {
        guard let data = FileIO.read(tokenURL),
              var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let token = obj[CredentialVault.mediaUserTokenKey] as? String,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        do {
            try CredentialVaultStore.shared.update { $0[CredentialVault.mediaUserTokenKey] = token }
        } catch {
            logger.error("apple music: keeping the token in the file, keychain write failed: \(String(describing: error), privacy: .public)")
            return
        }
        obj.removeValue(forKey: CredentialVault.mediaUserTokenKey)
        if let stripped = SafeSerialization.jsonData(obj, options: [.prettyPrinted]),
           FileIO.attempt("write", tokenURL, { try AppleMusicLoginWindowController.writeCredentialFile(stripped, to: tokenURL) }) {
            logger.notice("apple music: moved the user token from the file into the keychain")
        }
    }

    public var isConnected: Bool {
        if case .connected = state { return true }
        return false
    }

    /// 到期时刻:cookie 自带的过期时刻,没有时按 Apple 的 6 个月硬上限推算。未连接时为 nil。
    public var expiresAt: Date? { tokenInfo?.expiresAt }

    /// 是否该提示用户重连了(被拒过、已过期,或进入到期前两周)。
    public var needsRenewal: Bool {
        guard let expiresAt else { return false }
        return isRejected || expiresAt.timeIntervalSinceNow < Self.renewNoticeWindow
    }

    /// 打开内嵌登录窗口。已经开着就只是把它带到前台,不重复开。
    ///
    /// 打开前先清掉 WebView 里 apple.com 的登录态、等清理完成再加载登录页:持久化的 cookie store 里还躺着
    /// 上一份令牌时,轮询一秒内就会把它原样读回来,窗口一闪就关,「重新连接」只是把倒计时重置了、令牌还是
    /// 那份快到期(或已被拒)的。
    public func connect() {
        if let loginWindow {
            loginWindow.showWindow(nil)
            loginWindow.window?.makeKeyAndOrderFront(nil)
            return
        }
        guard !isConnecting else { return }
        isConnecting = true
        Self.clearAppleWebsiteData { [weak self] in
            guard let self, self.isConnecting, self.loginWindow == nil else { return }
            let controller = AppleMusicLoginWindowController(tokenURL: Self.tokenURL) { [weak self] success in
                guard let self else { return }
                self.loginWindow = nil
                self.isConnecting = false
                if success { self.refresh() }
            }
            self.loginWindow = controller
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// 断开:删掉令牌文件和保险箱里的令牌,并清掉 WebView 那份登录态(否则下次点"连接"会直接跳过登录页、
    /// 把同一个账号的令牌又写回来,用户会以为断开没生效)。
    public func disconnect() {
        FileIO.remove(Self.tokenURL)
        do {
            try CredentialVaultStore.shared.update { $0[CredentialVault.mediaUserTokenKey] = nil }
        } catch {
            logger.error("apple music: removing the token from the keychain failed: \(String(describing: error), privacy: .public)")
        }
        Self.clearAppleWebsiteData {}
        refresh()
    }

    /// 清掉默认 WebView 数据存储里 apple.com 的全部数据,完成后在主线程回调。
    private static func clearAppleWebsiteData(then completion: @escaping @MainActor () -> Void) {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { records in
            let apple = records.filter { $0.displayName.contains("apple.com") }
            guard !apple.isEmpty else {
                Task { @MainActor in completion() }
                return
            }
            store.removeData(ofTypes: types, for: apple) {
                Task { @MainActor in completion() }
            }
        }
    }
}

/// 内嵌的 Apple Music 登录窗口。只做一件事:把 Apple 的登录页显示出来,轮询 cookie store,
/// 一旦出现 `media-user-token` 就落盘并自动关窗。
///
/// 用轮询而不是监听导航完成:登录成功后 Apple 的页面会在**前端**继续走几步(授权、跳转、写 cookie),
/// `didFinish` 触发的时刻 cookie 未必已经写好;轮询只关心"cookie 出现了没有",跟页面走到哪一步无关。
@MainActor
final class AppleMusicLoginWindowController: NSWindowController, WKNavigationDelegate {
    private let tokenURL: URL
    private let completion: (Bool) -> Void
    private var webView: WKWebView!
    private var pollTimer: Timer?
    private var finished = false
    /// 先看到 media-user-token、但 itua 还没写上的时刻。用来给 itua 一段宽限期。
    private var tokenFirstSeenAt: Date?
    private let status = AppleMusicLoginPageStatus()
    private static let loginURL = URL(string: "https://music.apple.com/login")!

    /// 看到令牌后,最多再等这么久让 itua cookie 落地。等不到就留空交给引擎去问。
    /// 轮询 1 秒一次,8 秒给足 Apple 登录流程收尾的余量,又不至于让用户盯着已经登录成功的窗口干等。
    private static let storefrontGrace: TimeInterval = 8

    init(tokenURL: URL, completion: @escaping (Bool) -> Void) {
        self.tokenURL = tokenURL
        self.completion = completion

        let config = WKWebViewConfiguration()
        // 用持久化的默认 store:令牌写在 cookie 里,非持久化 store 一关窗就没了。
        config.websiteDataStore = .default()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 780), configuration: config)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 780),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = L10n.t("连接 Apple Music")
        window.identifier = NSUserInterfaceItemIdentifier("apple-music-login")
        let container = NSView(frame: web.frame)
        web.autoresizingMask = [.width, .height]
        container.addSubview(web)
        window.contentView = container
        window.center()
        window.isReleasedWhenClosed = false

        super.init(window: window)
        self.webView = web
        web.navigationDelegate = self
        window.delegate = self

        let overlay = NSHostingView(rootView: AppleMusicLoginOverlay(status: status) { [weak self] in self?.loadLoginPage() })
        overlay.sizingOptions = []
        overlay.frame = container.bounds
        overlay.autoresizingMask = [.width, .height]
        container.addSubview(overlay)
        // 藏掉而不只是画成空的:盖在网页上的视图留着会把点击接走。
        status.onChange = { [weak overlay] phase in overlay?.isHidden = phase == .shown }

        loadLoginPage()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollForToken() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func loadLoginPage() {
        status.phase = .loading
        webView.load(URLRequest(url: Self.loginURL))
    }

    /// 页面开始有内容了就把转圈撤掉。登录途中每次跳转也会走到这里,不重新盖上。
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        status.phase = .shown
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loadFailed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loadFailed(error)
    }

    private func loadFailed(_ error: Error) {
        guard !finished, !Self.isInterruption(error) else { return }
        logger.error("apple music: login page failed to load: \(String(describing: error), privacy: .public)")
        status.phase = .failed(ErrorText.describe(error))
    }

    /// 跳转途中旧的那次加载被新的顶掉也会报错,不是失败:取消,或 WebKit 的「帧加载被中断」(102)。
    private static func isInterruption(_ error: Error) -> Bool {
        let e = error as NSError
        return (e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled) || (e.domain == "WebKitErrorDomain" && e.code == 102)
    }

    private func pollForToken() {
        guard !finished else { return }
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            Task { @MainActor in
                guard let self, !self.finished else { return }
                guard let tokenCookie = cookies.first(where: { $0.name == "media-user-token" }),
                      !tokenCookie.value.isEmpty else { return }
                // storefront 取 Apple 标记账号所在区的 itua cookie。它和 media-user-token 由登录流程分别写入、
                // 不保证同时就位。别在这里退回 "us":猜错区会让取词端点全线 404、整个 Apple Music 源静默失效
                // (见 applemusic.go 的 applemusicLoadUserToken)。先给 itua 一段宽限期,实在等不到就**留空**,
                // 由引擎用 /v1/me/storefront 问权威答案(那个端点要 developer token,App 侧没有)。
                let itua = (cookies.first(where: { $0.name == "itua" })?.value ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !itua.isEmpty {
                    self.finish(token: tokenCookie.value, storefront: itua.lowercased(), expiresAt: tokenCookie.expiresDate)
                    return
                }
                guard let firstSeen = self.tokenFirstSeenAt else {
                    self.tokenFirstSeenAt = Date()
                    return
                }
                guard Date().timeIntervalSince(firstSeen) >= Self.storefrontGrace else { return }
                self.finish(token: tokenCookie.value, storefront: "", expiresAt: tokenCookie.expiresDate)
            }
        }
    }

    private func finish(token: String, storefront: String, expiresAt: Date?) {
        finished = true
        pollTimer?.invalidate()
        pollTimer = nil

        // 令牌进保险箱,文件只记店面和时间;保险箱写不进去(钥匙串锁着)时令牌照旧写进文件,下次打开设置页再挪。
        var fileToken: String? = token
        do {
            try CredentialVaultStore.shared.update { $0[CredentialVault.mediaUserTokenKey] = token }
            fileToken = nil
        } catch {
            logger.error("apple music: keychain write failed, token kept in the file: \(String(describing: error), privacy: .public)")
        }
        let payload = AppleMusicTokenFile.payload(token: fileToken, storefront: storefront, savedAt: Date(), expiresAt: expiresAt)
        guard let data = SafeSerialization.jsonData(payload, options: [.prettyPrinted]),
              FileIO.attempt("write", tokenURL, { try Self.writeCredentialFile(data, to: tokenURL) })
        else {
            // 落盘失败(磁盘满/权限)时当作没连上——宁可让用户再点一次,也不要显示成"已连接"却查不到歌词。
            completion(false)
            close()
            return
        }
        completion(true)
        close()
    }

    /// 凭据文件从创建那一刻起就是 0o600(先建同目录临时文件再改名),不存在「先按默认权限写好、再 chmod」
    /// 之间同机其它用户读得到的窗口。引擎侧写凭据文件同一档权限。
    static func writeCredentialFile(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(tmp.path, url.path) == 0 else {
            try? FileManager.default.removeItem(at: tmp)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

extension AppleMusicLoginWindowController: NSWindowDelegate {
    /// 用户自己把窗口关掉 = 放弃这次连接。计时器必须在这里停掉,否则窗口没了它还在跑。
    func windowWillClose(_ notification: Notification) {
        pollTimer?.invalidate()
        pollTimer = nil
        guard !finished else { return }
        finished = true
        completion(false)
    }
}

/// 登录窗里网页的状态:加载中、已经显示、没打开(带原因)。
@MainActor
private final class AppleMusicLoginPageStatus: ObservableObject {
    enum Phase: Equatable {
        case loading, shown
        case failed(String)
    }

    @Published var phase: Phase = .loading {
        didSet { if phase != oldValue { onChange?(phase) } }
    }
    var onChange: ((Phase) -> Void)?
}

/// 登录页出来之前盖在网页上的一层:转圈,或没打开的原因加「重试」。
private struct AppleMusicLoginOverlay: View {
    @ObservedObject var status: AppleMusicLoginPageStatus
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            switch status.phase {
            case .shown:
                EmptyView()
            case .loading:
                ProgressView().controlSize(.regular)
                Text(L10n.t("正在打开登录页…"))
                    .foregroundStyle(.secondary)
            case .failed(let reason):
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(spacing: 4) {
                    Text(L10n.t("无法打开 Apple Music 登录页"))
                        .font(.system(size: 15, weight: .semibold))
                    Text(reason)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                Button(L10n.t("重试"), action: retry)
                    .keyboardShortcut(.defaultAction)
                    .settingsProminentGlassButton(tint: .accentColor, inSheet: true)
            }
        }
        .font(.system(size: 13))
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
