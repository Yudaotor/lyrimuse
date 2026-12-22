import AppKit
import Combine
import LyrimuseCore
import Network
import OSLog

/// Firefox 系浏览器扩展的本机通道(`BrowserExtensionBridge`):只绑 `127.0.0.1:BrowserExtensionBridge.port`,
/// 扩展后台连 `/bridge` 升级成 WebSocket,先发 `hello` 再按标签页推报告,报告交给 `BrowserExtensionStore`。
///
/// 只收 `Origin` 是扩展页的连接(`BrowserExtensionBridge.acceptsOrigin`);握手后第一条不是 `hello`、或认不出是哪个浏览器
/// (连接是别的程序开的也算)就断开,认出了回 `welcome`,扩展收到它才算连上。扩展第一次连上某个浏览器时,把它配给扩展读得了的网站
/// (装扩展本身就是要用)。本机装着 Firefox 系浏览器才监听;端口被占用只记日志。HTTP 解析、分帧复用网页歌词那套
/// (`WebLyricsHTTP`、`WebSocketFrame`)。见 02 章决策 365、375。
@MainActor
final class BrowserExtensionServer: ObservableObject {
    static let shared = BrowserExtensionServer()
    static let maxConnections = 8
    /// 扩展发来的一帧最大多少:命令结果里的待播队列可能上百条。
    static let maxFramePayload = 4 * 1024 * 1024
    /// 监听失败(端口被占,多半是升级重启时旧进程还没放掉)之后隔多久再试。
    static let listenRetryDelay: TimeInterval = 30

    enum State: Equatable {
        case off
        case running
        case portInUse
        case failed(String)
    }

    @Published private(set) var state: State = .off
    /// 此刻连着的浏览器(bundle id)。
    @Published private(set) var connectedBrowsers: Set<String> = []
    /// 各浏览器最近一次连上的时刻,落盘在 `BrowserExtensionBridge.lastSeenDefaultsKey`。
    @Published private(set) var lastSeen: [String: Date] =
        BrowserExtensionBridge.decodeLastSeen(UserDefaults.standard.string(forKey: BrowserExtensionBridge.lastSeenDefaultsKey))

    /// 扩展状态那一句,设置页的浏览器气泡和首启引导共用。
    static func statusText(_ status: BrowserExtensionBridge.ExtensionStatus) -> String {
        switch status {
        case .connected: return L10n.t("已连接 Lyrimuse 扩展")
        case .installed: return L10n.t("已安装 Lyrimuse 扩展，打开播放页面时自动连接")
        case .missing: return L10n.t("未连接：请在此浏览器中安装 Lyrimuse 扩展")
        }
    }

    /// 设置页那一格显示什么、头像挂不挂角标,都按这个判。
    func status(for bundleID: String) -> BrowserExtensionBridge.ExtensionStatus {
        BrowserExtensionBridge.status(connected: connectedBrowsers.contains(bundleID), lastSeen: lastSeen[bundleID])
    }

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: BrowserExtensionConnection] = [:]
    private let log = Logger(subsystem: "me.yudaotor.lyrimuse", category: "browserext")

    private init() {}

    /// 装着走扩展的浏览器才开;已经开着就不动。`browserLaunched`:刚启动的那个 App 已核实是 Firefox 系浏览器,不再看装着的列表
    /// (那份列表隔 `GeckoBrowsers.recheckInterval` 才重扫)。
    func startIfNeeded(browserLaunched: Bool = false) {
        guard listener == nil else { return }
        guard browserLaunched || !BrowserExtensionBridge.browserBundleIDs().isEmpty else { return }
        BrowserExtensionStore.shared.setCommandSender { bundleID, payload in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { BrowserExtensionServer.shared.sendCommand(payload, to: bundleID) }
            }
        }
        startListening()
    }

    private var launchObserver: NSObjectProtocol?

    /// 还没在监听时,有 Firefox 系浏览器启动就开始监听:Lyrimuse 开着时才装上的,或装在 /Applications 子目录里、
    /// 启动那一刻没在跑的浏览器,不用重开 Lyrimuse 扩展才连得上。判是不是 Firefox 系要读它的 App 包,放在后台。见 02 章决策 376。
    func watchBrowserLaunches() {
        guard launchObserver == nil else { return }
        launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { note in
            guard let bundleID = WorkspaceAppNote.bundleID(note) else { return }
            MainActor.assumeIsolated {
                guard BrowserExtensionServer.shared.listener == nil else { return }
                DispatchQueue.global(qos: .utility).async {
                    guard GeckoBrowsers.isFirefoxCompatible(bundleID) else { return }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { BrowserExtensionServer.shared.startIfNeeded(browserLaunched: true) }
                    }
                }
            }
        }
    }

    private func startListening() {
        guard let port = NWEndpoint.Port(rawValue: BrowserExtensionBridge.port) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        let made: NWListener
        do {
            made = try NWListener(using: params)
        } catch {
            state = .failed(error.localizedDescription)
            log.error("listener create failed: \(error.localizedDescription, privacy: .public)")
            scheduleListenRetry()
            return
        }
        listener = made
        made.stateUpdateHandler = { [weak self, weak made] newState in
            MainActor.assumeIsolated {
                guard let self, let made, self.listener === made else { return }
                switch newState {
                case .ready:
                    self.state = .running
                    self.log.notice("listening on \(BrowserExtensionBridge.port, privacy: .public)")
                case .failed(let error):
                    if case .posix(let code) = error, code == .EADDRINUSE {
                        self.state = .portInUse
                    } else {
                        self.state = .failed(error.localizedDescription)
                    }
                    self.log.error("listener failed: \(error.localizedDescription, privacy: .public)")
                    self.listener?.cancel()
                    self.listener = nil
                    self.scheduleListenRetry()
                default:
                    break
                }
            }
        }
        made.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        made.start(queue: .main)
    }

    /// 命令发给这个浏览器的每条连接(开着几个配置时各一条,扩展各自在自己的标签页里找),结果由 `BrowserExtensionStore` 挑。
    fileprivate func sendCommand(_ payload: Data, to bundleID: String) {
        for connection in connections.values where connection.bundleID == bundleID { connection.sendText(payload) }
    }

    /// 在这个浏览器里打开扩展商店页(用默认浏览器打开的话,默认是 Safari、Chrome 的人装不进 Firefox)。
    static func openAddonPage(in bundleID: String) {
        let url = BrowserExtensionBridge.addonPageURL
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            ExternalOpener.open(url)
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    private func scheduleListenRetry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.listenRetryDelay) { [weak self] in
            MainActor.assumeIsolated { self?.startIfNeeded() }
        }
    }

    fileprivate func rejectedBrowser(_ name: String) {
        log.notice("closed a connection from an unrecognized browser \(name, privacy: .public)")
    }

    private func accept(_ nw: NWConnection) {
        guard connections.count < Self.maxConnections else {
            nw.cancel()
            return
        }
        let connection = BrowserExtensionConnection(nw: nw, server: self)
        guard connection.isLoopback else {
            nw.cancel()
            return
        }
        connections[ObjectIdentifier(connection)] = connection
        connection.start()
    }

    fileprivate func handle(_ request: WebLyricsHTTP.Request, on connection: BrowserExtensionConnection) {
        guard request.method == "GET", request.path == BrowserExtensionBridge.path, request.isWebSocketUpgrade,
              let key = request.headers["sec-websocket-key"] else {
            connection.respondAndClose(WebLyricsHTTP.response(status: 404, reason: "Not Found"))
            return
        }
        guard BrowserExtensionBridge.acceptsOrigin(request.headers["origin"]) else {
            log.notice("rejected a connection from origin \(request.headers["origin"] ?? "-", privacy: .public)")
            connection.respondAndClose(WebLyricsHTTP.response(status: 403, reason: "Forbidden"))
            return
        }
        connection.upgrade(key: key)
    }

    fileprivate func identified(_ connection: BrowserExtensionConnection, bundleID: String, extensionVersion: String) {
        let firstTime = lastSeen[bundleID] == nil
        BrowserExtensionStore.shared.connectionOpened(bundleID: bundleID)
        markSeen(bundleID)
        refreshConnected()
        log.notice("extension \(extensionVersion.isEmpty ? "-" : extensionVersion, privacy: .public) identified as \(bundleID, privacy: .public)")
        if let welcome = SafeSerialization.jsonData(["type": "welcome"]) { connection.sendText(welcome) }
        guard firstTime else { return }
        for platformID in BrowserExtensionBridge.supportedPlatformIDs.sorted()
        where !BrowserPairing.isPaired(bundleID, platformID: platformID) {
            BrowserPairing.trustAndPair(bundleID, platformID: platformID)
            log.notice("paired \(bundleID, privacy: .public) with \(platformID, privacy: .public) on its first extension connection")
        }
    }

    fileprivate func closed(_ connection: BrowserExtensionConnection) {
        guard connections.removeValue(forKey: ObjectIdentifier(connection)) != nil else { return }
        if let bundleID = connection.bundleID {
            BrowserExtensionStore.shared.connectionClosed(bundleID: bundleID)
            markSeen(bundleID)
        }
        refreshConnected()
    }

    private func markSeen(_ bundleID: String) {
        lastSeen[bundleID] = Date()
        UserDefaults.standard.set(BrowserExtensionBridge.encodeLastSeen(lastSeen), forKey: BrowserExtensionBridge.lastSeenDefaultsKey)
    }

    private func refreshConnected() {
        let now = Set(connections.values.compactMap(\.bundleID))
        if now != connectedBrowsers { connectedBrowsers = now }
    }
}

/// 一条扩展连接:先按 HTTP 收请求头,升级后只收文本帧(JSON)和控制帧。都在主队列上跑。
@MainActor
final class BrowserExtensionConnection {
    let nw: NWConnection
    private weak var server: BrowserExtensionServer?
    private var buffer = Data()
    private var upgraded = false
    private var closed = false
    private(set) var bundleID: String?
    static let requestTimeout: TimeInterval = 10

    init(nw: NWConnection, server: BrowserExtensionServer) {
        self.nw = nw
        self.server = server
    }

    var isLoopback: Bool {
        guard case let .hostPort(host, _) = nw.endpoint else { return false }
        switch host {
        case .ipv4(let address): return address.isLoopback
        case .ipv6(let address): return address.isLoopback
        default: return false
        }
    }

    func start() {
        nw.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.close()
                default: break
                }
            }
        }
        nw.start(queue: .main)
        receive()
        // 升级后十秒内没发 hello(认不出是哪个浏览器)同样断开。
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.requestTimeout) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.bundleID == nil else { return }
                self.close()
            }
        }
    }

    private func receive() {
        nw.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if let data, !data.isEmpty {
                    self.buffer.append(data)
                    self.process()
                }
                if isComplete || error != nil {
                    self.close()
                } else if !self.closed {
                    self.receive()
                }
            }
        }
    }

    private func process() {
        if !upgraded {
            switch WebLyricsHTTP.parse(buffer) {
            case .needMore: return
            case .invalid:
                respondAndClose(WebLyricsHTTP.response(status: 400, reason: "Bad Request"))
            case let .request(request, consumed):
                buffer.removeFirst(consumed)
                server?.handle(request, on: self)
            }
            return
        }
        while !closed {
            switch WebSocketFrame.decode(buffer, maxPayload: BrowserExtensionServer.maxFramePayload) {
            case .needMore: return
            case .invalid:
                close()
                return
            case let .frame(frame):
                buffer.removeFirst(frame.consumed)
                switch frame.opcode {
                case WebSocketFrame.Opcode.close.rawValue:
                    send(WebSocketFrame.encode(Data(), opcode: .close), thenClose: true)
                    return
                case WebSocketFrame.Opcode.ping.rawValue:
                    send(WebSocketFrame.encode(frame.payload, opcode: .pong))
                case WebSocketFrame.Opcode.text.rawValue:
                    message(frame.payload)
                default:
                    break
                }
            }
        }
    }

    private func message(_ payload: Data) {
        guard let decoded = BrowserExtensionBridge.decode(payload) else { return }
        switch decoded {
        case .hello(let hello):
            guard bundleID == nil else { return }
            guard let id = BrowserExtensionBridge.bundleID(for: hello, peerPort: peerPort) else {
                server?.rejectedBrowser(hello.browserName)
                close()
                return
            }
            bundleID = id
            server?.identified(self, bundleID: id, extensionVersion: hello.extensionVersion)
        case .report(let report):
            guard let bundleID else { return }
            BrowserExtensionStore.shared.ingest(report, bundleID: bundleID)
        case .gone(let tab):
            guard let bundleID else { return }
            BrowserExtensionStore.shared.remove(tab: tab, bundleID: bundleID)
        case .result(let id, let value):
            guard let bundleID else { return }
            BrowserExtensionStore.shared.resolve(id: id, value: value, bundleID: bundleID)
        }
    }

    func sendText(_ payload: Data) {
        guard !closed, upgraded, bundleID != nil else { return }
        send(WebSocketFrame.encode(payload, opcode: .text))
    }

    /// 连接对方(扩展所在浏览器)的端口,用来按进程认是哪个浏览器。
    private var peerPort: UInt16? {
        if case let .hostPort(_, port) = nw.endpoint { return port.rawValue }
        return nil
    }

    func respondAndClose(_ data: Data) {
        guard !closed else { return }
        send(data, thenClose: true)
    }

    func upgrade(key: String) {
        guard !closed else { return }
        upgraded = true
        send(WebLyricsHTTP.upgradeResponse(key: key))
    }

    private func send(_ data: Data, thenClose: Bool = false) {
        nw.send(content: data, completion: .contentProcessed { [weak self] _ in
            MainActor.assumeIsolated {
                if thenClose { self?.close() }
            }
        })
    }

    func close() {
        guard !closed else { return }
        closed = true
        nw.stateUpdateHandler = nil
        nw.cancel()
        server?.closed(self)
    }
}
