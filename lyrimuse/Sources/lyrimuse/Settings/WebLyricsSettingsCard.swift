import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import LyrimuseCore
import SwiftUI

/// 「歌词显示 › 歌词窗口」的「网页歌词」那一组:编辑台工具栏「网页歌词」浮层和「全部设置」抽屉的「网页歌词」组都调它
/// (同另外几组,一份视图两个宿主;排法同悬浮歌词的 `OverlayObsSettingsRows`)。样式就是歌词窗口完整尺寸那一套。见 19 章。
struct LyricsWindowWebSettingsRows: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var server = WebLyricsServer.screen
    @State private var links = WebLyricsLANLinks()
    @Environment(\.settingsInPopover) private var inPopover

    private var rows: WebLyricsSettingsRows {
        WebLyricsSettingsRows(enabled: settings.webLyricsEnabled, failed: server.failedToStart, allowsLAN: settings.webLyricsAllowLAN)
    }

    var body: some View {
        let rows = self.rows
        // 浮层里二维码单独一组、紧接在「局域网」后面,分列时排在最后一列最上面,不用滚就看得到(14 章决策 395)。
        // 「全部设置」抽屉里照旧夹在访问链接和备用链接之间。
        let qrGroup = rows.separatesQRCode(inPopover: inPopover, hasLink: links.host != nil)
        SettingsRowGroupStack {
            SettingsRowGroup {
                // 行上不挂 Beta:两个宿主(工具栏浮层、抽屉组卡)的标题上已经标了。
                SettingsRow(icon: "globe", title: L10n.t("网页歌词"),
                            subtitle: L10n.t("在浏览器中显示歌词窗口")) {
                    SettingsSwitch(isOn: $settings.webLyricsEnabled)
                }
                CardDivider()
                SettingsRow(icon: "safari", title: L10n.t("本机地址"),
                            subtitle: rows.showsAddress ? server.localURL.absoluteString : L10n.t("开启后可用")) {
                    if rows.showsAddress {
                        WebLyricsOpenButton(title: L10n.t("在浏览器中打开"), url: server.localURL, enabled: server.isRunning)
                    }
                }
                WebLyricsProblemRow(server: server)
            }
            SettingsRowGroup(title: L10n.t("局域网")) {
                SettingsRow(icon: "wifi", title: L10n.t("允许局域网访问"),
                            subtitle: L10n.t("同一网络中的设备可通过带密钥的链接访问")) {
                    SettingsSwitch(isOn: $settings.webLyricsAllowLAN)
                }
                if rows.showsRemoteAccess { WebLyricsFirewallRow() }
                if settings.webLyricsAllowLAN {
                    CardDivider()
                    SettingsRow(icon: "playpause", title: L10n.t("允许远程控制"),
                                subtitle: L10n.t("可在其他设备上控制播放、跳转歌词")) {
                        SettingsSwitch(isOn: $settings.webLyricsAllowLANControl)
                    }
                }
                if rows.showsRemoteAccess {
                    WebLyricsLANLinkRows(links: links, remoteViewers: server.remoteViewerCount, showsQRCode: !qrGroup)
                    CardDivider()
                    WebLyricsRegenerateRow { settings.regenerateWebLyricsToken() }
                }
            }
            if qrGroup {
                SettingsRowGroup { WebLyricsQRCodes(links: links, compact: true) }
            }
            SettingsRowGroup(title: L10n.t("高级")) {
                WebLyricsPortRow(value: $settings.webLyricsPort, otherPort: settings.obsLyricsPort,
                                 duplicateMessage: L10n.t("该端口已被 OBS 输出使用"),
                                 note: settings.webLyricsAllowLAN ? L10n.t("更改后需重新扫码连接") : L10n.t("更改后需重新打开本机地址"))
            }
        }
        .onAppear {
            links.refresh(server)
            if rows.showsRemoteAccess { WebLyricsFirewallStatus.shared.refresh() }
        }
        .onChange(of: settings.webLyricsAllowLAN) { _, _ in links.refresh(server) }
        .onChange(of: rows.showsRemoteAccess) { _, shown in
            if shown { WebLyricsFirewallStatus.shared.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if rows.showsRemoteAccess { WebLyricsFirewallStatus.shared.refresh() }
        }
        .onChange(of: settings.webLyricsToken) { _, _ in links.refresh(server) }
        .onChange(of: settings.webLyricsPort) { _, _ in links.refresh(server) }
        .onChange(of: server.state) { _, _ in links.refresh(server) }
    }
}

/// 「歌词显示 › 悬浮歌词」的「OBS」那一组:编辑台工具栏「OBS」浮层和「全部设置」抽屉的「OBS」组都调它
/// (同另外几组,一份视图两个宿主)。样式就是悬浮歌词那一套。见 19 章。
struct OverlayObsSettingsRows: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var server = WebLyricsServer.obs
    @State private var links = WebLyricsLANLinks()

    private var rows: WebLyricsSettingsRows {
        WebLyricsSettingsRows(enabled: settings.obsLyricsEnabled, failed: server.failedToStart, allowsLAN: settings.obsLyricsAllowLAN)
    }

    var body: some View {
        let rows = self.rows
        SettingsRowGroupStack {
            SettingsRowGroup {
                SettingsRow(icon: "video", title: L10n.t("OBS 输出"),
                            subtitle: L10n.t("作为浏览器源叠加到直播画面，宽高设为 OBS 画布尺寸")) {
                    SettingsSwitch(isOn: $settings.obsLyricsEnabled)
                }
                CardDivider()
                // 起不来的原因紧跟着地址:排到歌名卡后面时,工具栏浮层矮一点就折进「更多」里看不到。
                SettingsRow(icon: "link", title: L10n.t("浏览器源地址"),
                            subtitle: rows.showsAddress ? server.localURL.absoluteString : L10n.t("开启后可用")) {
                    if rows.showsAddress {
                        HStack(spacing: 8) {
                            WebLyricsOpenButton(title: L10n.t("预览"), url: server.previewURL, enabled: server.isRunning)
                            if rows.offersCopy { CopyLinkButton(url: server.localURL) }
                        }
                    }
                }
                WebLyricsProblemRow(server: server)
                CardDivider()
                SettingsRow(icon: "music.note", title: L10n.t("歌名卡"), subtitle: ObsSongCardLabel.subtitle(for: settings.obsSongCard)) {
                    SettingsGlassMenuPicker(
                        selection: Binding(
                            get: { settings.obsSongCard },
                            set: { mode in
                                guard settings.obsSongCard != mode else { return }
                                settings.obsSongCard = mode
                            }),
                        options: WebLyricsObsPayload.SongCard.allCases,
                        label: ObsSongCardLabel.text(for:),
                        compact: true)
                }
            }
            SettingsRowGroup(title: L10n.t("局域网")) {
                SettingsRow(icon: "wifi", title: L10n.t("允许局域网访问"),
                            subtitle: L10n.t("同一网络中的设备可通过带密钥的链接访问")) {
                    SettingsSwitch(isOn: $settings.obsLyricsAllowLAN)
                }
                if rows.showsRemoteAccess {
                    WebLyricsFirewallRow()
                    WebLyricsLANLinkRows(links: links, remoteViewers: server.remoteViewerCount, showsQRCode: false)
                    CardDivider()
                    WebLyricsRegenerateRow { settings.regenerateObsLyricsToken() }
                }
            }
            SettingsRowGroup(title: L10n.t("高级")) {
                WebLyricsPortRow(value: $settings.obsLyricsPort, otherPort: settings.webLyricsPort,
                                 duplicateMessage: L10n.t("该端口已被网页歌词使用"), note: L10n.t("更改后需同步修改 OBS 中的地址"))
            }
        }
        .onAppear {
            links.refresh(server)
            if rows.showsRemoteAccess { WebLyricsFirewallStatus.shared.refresh() }
        }
        .onChange(of: settings.obsLyricsAllowLAN) { _, _ in links.refresh(server) }
        .onChange(of: rows.showsRemoteAccess) { _, shown in
            if shown { WebLyricsFirewallStatus.shared.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if rows.showsRemoteAccess { WebLyricsFirewallStatus.shared.refresh() }
        }
        .onChange(of: settings.obsLyricsToken) { _, _ in links.refresh(server) }
        .onChange(of: settings.obsLyricsPort) { _, _ in links.refresh(server) }
        .onChange(of: server.state) { _, _ in links.refresh(server) }
    }
}

/// 歌名卡几档的名字和说明(说明只讲选中的那一档)。
enum ObsSongCardLabel {
    static func text(for mode: WebLyricsObsPayload.SongCard) -> String {
        switch mode {
        case .off: return L10n.t("不显示")
        case .always: return L10n.t("一直显示")
        case .songChange: return L10n.t("换歌时显示")
        }
    }

    static func subtitle(for mode: WebLyricsObsPayload.SongCard) -> String {
        switch mode {
        case .off: return L10n.t("只显示歌词")
        case .always: return L10n.t("左上角显示歌名、歌手和封面")
        case .songChange: return L10n.t("换歌后显示 5 秒，无歌词时一直显示")
        }
    }
}

// MARK: - 网页歌词和 OBS 两组共用的零件(各自的设置分开存,只是长得一样)

extension WebLyricsServer {
    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    /// 开着却没起来;正在启动(还是 `.off`)不算。
    var failedToStart: Bool {
        switch state {
        case .portInUse, .failed: return true
        case .off, .running: return false
        }
    }
}

/// 局域网链接那几行显示的地址(Core `WebLyricsLANAddress`),有别的设备连着时加「已连接 N 台设备」(这台 Mac 自己开的不算)。
enum WebLyricsLANSummary {
    @MainActor
    static func address(_ link: URL, remoteViewers: Int = 0) -> String {
        let address = WebLyricsLANAddress.text(of: link) ?? ""
        guard remoteViewers > 0 else { return address }
        return String(format: L10n.t("%@ · 已连接 %lld 台设备"), address, remoteViewers)
    }
}

/// 局域网的两条链接:`.local`(二维码用它,换了 IP 也有效)和 IP。没有局域网 IP 时都不给(`.local` 名字断网时也拿得到,
/// 但那时谁也连不上);拿不到 `.local` 名字时 `host` 退回 IP、不另给 IP 那一条。
struct WebLyricsLANLinks {
    var host: URL?
    var ip: URL?

    init() {}

    @MainActor
    init(_ server: WebLyricsServer) { refresh(server) }

    @MainActor
    mutating func refresh(_ server: WebLyricsServer) {
        guard let ipURL = server.lanIPURL else {
            host = nil
            ip = nil
            return
        }
        if let hostURL = server.lanHostURL {
            host = hostURL
            ip = ipURL
        } else {
            host = ipURL
            ip = nil
        }
    }
}

/// 局域网链接那几行:访问链接(可带二维码)和备用链接(IP 地址)。行上只显示地址不带密钥(OBS 那一组在「全部设置」里
/// 常驻显示,直播、录屏时会拍进画面),访问链接那一行后面带上别的设备连进来几个页面。
private struct WebLyricsLANLinkRows: View {
    let links: WebLyricsLANLinks
    let remoteViewers: Int
    let showsQRCode: Bool

    var body: some View {
        CardDivider()
        SettingsRow(icon: "link", title: L10n.t("访问链接"),
                    subtitle: links.host.map { WebLyricsLANSummary.address($0, remoteViewers: remoteViewers) }
                        ?? L10n.t("未连接局域网")) {
            if let host = links.host { CopyLinkButton(url: host) }
        }
        if showsQRCode { WebLyricsQRCodes(links: links, compact: false) }
        if let ip = links.ip {
            CardDivider()
            SettingsRow(icon: "network", title: L10n.t("备用链接（IP 地址）"), subtitle: WebLyricsLANSummary.address(ip)) {
                CopyLinkButton(url: ip)
            }
        }
    }
}

/// 局域网链接的二维码。两个链接都有时并排两个:主机名那个地址不随网络变,但不少安卓浏览器解析不了 `.local`,扫了打不开;IP 那个安卓
/// 也能开。按设备标(iPhone、iPad / 安卓),扫的人不用懂两种链接的区别。只有 IP 时就一个、不标。
///
/// `compact` 给浮层用:码小一号,说明放到右边、设备名放到码上面。浮层露出来的高度只有一百来点、底下还有一截渐隐,
/// 说明和设备名排在码下面的话正好落在渐隐里。
private struct WebLyricsQRCodes: View {
    let links: WebLyricsLANLinks
    let compact: Bool

    var body: some View {
        if let host = links.host {
            if compact {
                HStack(alignment: .bottom, spacing: 12) {
                    tiles(host)
                    caption
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: side + 2 * quietZone)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            } else {
                VStack(spacing: 6) {
                    HStack(alignment: .top, spacing: 24) { tiles(host) }
                    caption
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 12)
            }
        }
    }

    private var side: CGFloat { compact ? 90 : 120 }
    private var quietZone: CGFloat { compact ? 7 : 8 }

    private var caption: some View {
        Text(L10n.t("使用相机扫描二维码"))
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private func tiles(_ host: URL) -> some View {
        tile(host, label: links.ip == nil ? nil : L10n.t("iPhone、iPad"))
        if let ip = links.ip { tile(ip, label: L10n.t("Android")) }
    }

    @ViewBuilder private func tile(_ url: URL, label: String?) -> some View {
        if let qr = WebLyricsQRCode.image(for: url.absoluteString) {
            VStack(spacing: 4) {
                if compact { name(label) }
                Image(nsImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: side, height: side)
                    .padding(quietZone)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityLabel(label ?? L10n.t("访问链接"))
                if !compact { name(label) }
            }
        }
    }

    @ViewBuilder private func name(_ label: String?) -> some View {
        if let label {
            Text(label)
                .font(.caption)
                .fontWeight(.medium)
        }
    }
}

/// 「重置访问密钥」:点一次变成「确认重置」,4 秒内再点才换密钥(放在浮层里,不弹确认框)。
private struct WebLyricsRegenerateRow: View {
    let regenerate: () -> Void
    @State private var armed = false
    /// 每次进入「确认重置」加一;4 秒到点时对不上就不收(期间确认过又重新点了「重置」,上一次的计时不能提前收掉新的)。
    @State private var armToken = 0

    var body: some View {
        SettingsRow(icon: "arrow.triangle.2.circlepath", title: L10n.t("重置访问密钥"), subtitle: L10n.t("已分享的链接将失效")) {
            Button(armed ? L10n.t("确认重置") : L10n.t("重置")) {
                if armed {
                    armed = false
                    regenerate()
                } else {
                    armed = true
                    armToken += 1
                    let token = armToken
                    Task {
                        try? await Task.sleep(for: .seconds(4))
                        if armToken == token { armed = false }
                    }
                }
            }
            .controlSize(.small)
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
            .tint(armed ? .red : nil)
        }
    }
}

/// 端口输入:回车或离开输入框时提交,不在范围里、跟另一个服务的端口相同都不改、提示一行。
private struct WebLyricsPortRow: View {
    @Binding var value: Int
    let otherPort: Int
    let duplicateMessage: String
    let note: String
    @State private var text = ""
    @State private var problem: WebLyricsPort.EntryProblem?
    @FocusState private var focused: Bool

    var body: some View {
        SettingsRow(icon: "number", title: L10n.t("端口"), subtitle: problem.map(message) ?? note,
                    subtitleTint: problem == nil ? nil : .red) {
            TextField("", text: $text)
                .multilineTextAlignment(.center)
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 50)
                .focused($focused)
                .controlSize(.small)
                .settingsGlassTextField(focused: focused, invalid: problem != nil)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
                .onChange(of: text) { _, _ in problem = nil }
                .accessibilityLabel(L10n.t("端口"))
        }
        .onAppear {
            text = String(value)
            // 浮层弹出时系统会把焦点给第一个输入框;端口框不该一打开就接键盘输入。
            DispatchQueue.main.async { focused = false }
        }
        .onChange(of: value) { _, newValue in text = String(newValue) }
    }

    private func commit() {
        switch WebLyricsPort.check(text, otherPort: otherPort) {
        case .success(let port):
            problem = nil
            if port != value { value = port }
        case .failure(let reason):
            problem = reason
        }
    }

    private func message(_ reason: WebLyricsPort.EntryProblem) -> String {
        switch reason {
        case .invalid:
            return String(format: L10n.t("端口须介于 %lld 至 %lld 之间"),
                          WebLyricsPort.range.lowerBound, WebLyricsPort.range.upperBound)
        case .duplicate:
            return duplicateMessage
        }
    }
}

/// 这台 Mac 的应用防火墙挡不挡 Lyrimuse 的传入连接(`ApplicationFirewall`)。网页歌词、OBS 两组共用一份;服务和局域网访问都开着时,
/// 设置页出现、开关打开、App 回到前台(用户可能刚去系统设置里改过)时各查一次,`socketfilterfw` 在后台线程跑。
@MainActor
final class WebLyricsFirewallStatus: ObservableObject {
    static let shared = WebLyricsFirewallStatus()

    @Published private(set) var blocksIncoming = false
    private var checking = false

    private init() {}

    func refresh() {
        guard !checking, let path = Bundle.main.executablePath else { return }
        checking = true
        DispatchQueue.global(qos: .utility).async {
            let blocked = ApplicationFirewall.blocksIncoming(executablePath: path)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.blocksIncoming = blocked
                    self.checking = false
                }
            }
        }
    }
}

/// 局域网访问开着、系统防火墙却挡着别的设备时的那一行:别的设备连得上端口、却收不到任何回应,不说出来用户只会以为链接坏了。
private struct WebLyricsFirewallRow: View {
    @ObservedObject private var firewall = WebLyricsFirewallStatus.shared
    private static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall")!

    var body: some View {
        if firewall.blocksIncoming {
            CardDivider()
            SettingsRow(icon: "exclamationmark.triangle.fill", iconTint: .orange, title: L10n.t("系统防火墙挡住了其他设备"),
                        subtitle: L10n.t("在防火墙设置中允许 Lyrimuse 的传入连接后，其他设备才能打开链接")) {
                Button(L10n.t("打开防火墙设置")) { ExternalOpener.open(Self.settingsURL) }
                    .controlSize(.small)
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
            }
        }
    }
}

/// 启动失败的说明(端口被占用、跟另一个撞了、别的错误),开关关着时不显示。
private struct WebLyricsProblemRow: View {
    @ObservedObject var server: WebLyricsServer

    var body: some View {
        if let text = problem {
            CardDivider()
            SettingsRow(icon: "exclamationmark.triangle.fill", iconTint: .orange, title: text) { EmptyView() }
        }
    }

    private var problem: String? {
        switch server.state {
        case .portInUse:
            return String(format: L10n.t("端口 %lld 已被占用，服务无法启动"), server.port)
        case .failed(let reason):
            return String(format: L10n.t("服务无法启动：%@"), reason)
        case .off, .running:
            return nil
        }
    }
}

/// 「在浏览器中打开」「预览」:服务没在跑时打开只会是连不上的页面,按钮置灰。
private struct WebLyricsOpenButton: View {
    let title: String
    let url: URL
    let enabled: Bool

    var body: some View {
        Button {
            ExternalOpener.open(url)
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 11, weight: .medium))
        }
        .controlSize(.small)
        .settingsGlassButtons()
        .buttonBorderShape(.capsule)
        .disabled(!enabled)
    }
}

/// 链接的二维码(纠错 M 档,按整数倍放大成位图,显示时不插值)。
@MainActor
enum WebLyricsQRCode {
    /// 按链接各存一份:访问链接、备用链接两个二维码并排画,只存一张的话每次重画两张互相挤掉、都要重算。
    /// 链接只在换网络、换端口、重置密钥时变,攒到 8 张就清空重来。
    private static var cache: [String: NSImage] = [:]

    static func image(for text: String) -> NSImage? {
        if let cached = cache[text] { return cached }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        if cache.count >= 8 { cache.removeAll() }
        cache[text] = image
        return image
    }
}
