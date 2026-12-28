import AppKit
import Foundation
import LyrimuseCore
import SwiftUI

/// 「辅助功能」权限的**唯一状态源**,设置页「播放器」那张卡和引导页那一步共用。
///
/// 替播放器读、按它们的界面:Amazon Music 读进度和按播放模式按钮,QQ 音乐 / 网易云按自己的菜单,酷狗 / 汽水音乐按喜欢(`PlaybackPlayer.accessibilityUse`)。
/// 判据是 `Set<PlaybackPlayer>.playersNeedingAccessibility`。授权是整个 App 一份,两个界面都只摆**一行**,
/// 替哪几家要只出现在「为什么要这项授权」那句里(`AccessibilityPermissionGuide.reason`)。
///
/// macOS 27.3 起用户可以只放行某几个 App(Core `AccessibilityAccess`):这一行按用着的播放器判,没放行的点名说;
/// 要看所有 App 的功能(菜单栏正中歌词、触控栏输入时收起)看 `coversAllApps`。更早的系统只有总开关,分不出「没问过」和「拒绝了」。
///
/// 两个界面在出现时、回到前台时和定时轮询里调 `refresh()`;27.3 起另听系统的授权变化通知。见 14 章决策 360。
@MainActor
final class AccessibilityPermission: ObservableObject {
    static let shared = AccessibilityPermission()

    /// 要授权访问谁。
    enum Need {
        case players([PlaybackPlayer])
        /// 播放器以外的 App(浏览器、Pear Desktop),按 bundle id。
        case apps([String])
        case everything

        @MainActor var bundleIDs: [String] {
            switch self {
            case let .players(players): return players.map(AccessibilityPermission.target)
            case let .apps(ids): return ids
            case .everything: return []
            }
        }
    }

    /// 放行到哪一步、盯着的那些 App 里放行了哪些。界面靠它变化重画,判定走 `AccessibilityAccess` 现问。
    @Published private(set) var snapshot: AccessibilityAccess.Snapshot
    @Published private(set) var prompted = false
    /// 这台机器上授权成功过(`PermissionGrantMemory`)。没授权时据此说「授权已失效」、按钮直接开系统设置。
    @Published private(set) var everGranted: Bool

    /// 至少放行了一个 App。
    var trusted: Bool { snapshot.scope != .none }
    /// 放行了全部 App;旧系统上就是授权了。
    var coversAllApps: Bool { snapshot.scope == .full }

    private var lastInProcess: AccessibilityAccess.Snapshot?
    private var lastFreshCheck: Date?
    private var freshCheckInFlight = false
    /// 没有全部放行、用户又正在用 Lyrimuse 时,隔这么久用新进程核一次:授权变化通知漏了也能跟上。
    private static let freshCheckInterval: TimeInterval = 10
    /// 系统在写完授权记录之前就发通知,晚一点再查。
    private nonisolated static let changeSettleSecs: TimeInterval = 1

    private init() {
        snapshot = AccessibilityAccess.current([])
        everGranted = PermissionGrantMemory.everGranted(PermissionGrantMemory.accessibilityKey)
        noteGranted()
        guard AccessibilityAccess.isScoped else { return }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.changeSettleSecs) {
                MainActor.assumeIsolated { self?.checkInFreshProcess() }
            }
        }
    }

    /// 这套选择下要替哪几家说话:需要 ∩ 装了。没装的播放器没有界面可读;只装了另一个程序的版本(iPad 版网易云)也不算,
    /// 读的是本体的菜单和界面。
    func visiblePlayers(for selection: Set<PlaybackPlayer>) -> [PlaybackPlayer] {
        selection.playersNeedingAccessibility.filter { player in
            PlayerBundleAliases.isInstalled(player, includingOtherClients: false)
        }
    }

    /// 问这一家的授权时对准的 bundle id(在跑的版本,其次装着的)。
    static func target(_ player: PlaybackPlayer) -> String {
        PlayerBundleAliases.automationBundleID(for: player)
    }

    /// 这几家里还没放行的。
    func missing(_ players: [PlaybackPlayer]) -> [PlaybackPlayer] {
        players.filter { !AccessibilityAccess.allows(Self.target($0)) }
    }

    func isMet(_ need: Need) -> Bool {
        switch need {
        case let .players(players): return missing(players).isEmpty
        case let .apps(ids): return trusted && ids.allSatisfy { AccessibilityAccess.allows($0) }
        case .everything: return coversAllApps
        }
    }

    /// 自动跳过广告要按的那几个 App:配对给 YouTube Music 的浏览器,和装着的 Pear Desktop。
    static var adSkipApps: [String] {
        BrowserPairing.pairedBrowsers(platformID: "youtubeMusic")
            + (PlayerBundleAliases.isInstalled(.pearDesktop) ? [PearDesktopAdSkip.bundleID] : [])
    }

    /// 重读授权状态(几次系统调用,可以定时调)。
    func refresh() {
        guard AccessibilityAccess.isScoped else {
            publish([])
            return
        }
        let ids = trackedIDs
        let inProcess = AccessibilityAccess.snapshot(of: ids, AccessibilityAccess.system)
        let changed = lastInProcess.map { $0 != inProcess } ?? false
        lastInProcess = inProcess
        publish(ids)
        let due = lastFreshCheck.map { Date().timeIntervalSince($0) > Self.freshCheckInterval } ?? true
        if changed || (!coversAllApps && NSApp.isActive && due) { checkInFreshProcess() }
    }

    private var trackedIDs: Set<String> {
        let players = Set(PlaybackPlayer.allCases).playersNeedingAccessibility.map(Self.target)
        return Set(players + Self.adSkipApps).filter { !$0.isEmpty }
    }

    private func publish(_ ids: Set<String>) {
        let now = AccessibilityAccess.current(ids)
        if now != snapshot { snapshot = now }
        noteGranted()
    }

    private func checkInFreshProcess() {
        guard !freshCheckInFlight else { return }
        freshCheckInFlight = true
        let ids = trackedIDs
        DispatchQueue.global(qos: .utility).async { [weak self] in
            AccessibilityAccess.checkInFreshProcess(ids)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.freshCheckInFlight = false
                    self.lastFreshCheck = Date()
                    self.publish(ids)
                }
            }
        }
    }

    private func noteGranted() {
        guard trusted, !everGranted else { return }
        PermissionGrantMemory.record(PermissionGrantMemory.accessibilityKey)
        everGranted = true
    }

    /// 行尾那颗按钮:没弹过对话框、也没授权过时先弹(系统会把 Lyrimuse 加进列表、对话框里自带「打开系统设置」),
    /// 否则直接开设置。授权失效时列表里还留着旧的那条,弹对话框不会替换它。
    /// 27.3 起系统不保证弹框,请求之后一律接着开设置,点了总有反应。
    func handleAction(_ need: Need) {
        let revoked = everGranted && !trusted
        if AccessibilityAccess.isScoped {
            if !prompted, !revoked { request(need) }
            prompted = true
            openSystemSettings()
        } else if prompted || everGranted {
            openSystemSettings()
        } else {
            prompted = true
            request(need)
        }
        refresh()
    }

    private func request(_ need: Need) {
        if case .everything = need {
            AccessibilityAccess.request([], everything: true)
        } else {
            AccessibilityAccess.request(need.bundleIDs)
        }
    }

    func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            ExternalOpener.open(url)
        }
    }

    // MARK: - 两个界面共用的措辞

    var actionTitle: String {
        prompted || everGranted || AccessibilityAccess.isScoped ? L10n.t("打开系统设置") : L10n.t("请求权限")
    }

    func caption(_ players: [PlaybackPlayer]) -> String {
        guard trusted else { return everGranted ? L10n.t("授权已失效") : L10n.t("未获授权") }
        let missing = missing(players)
        return missing.isEmpty ? L10n.t("已授权") : L10n.formatNames(L10n.t("未授权访问%@"), playerNames(missing))
    }

    /// 系统设置里那一页的路径。macOS 27 和 27.3 各改过一次名字,TCC 类型和设置深链仍是 Accessibility。
    private var settingsPath: String {
        if AccessibilityAccess.isScoped { return L10n.t("系统设置 › 隐私与安全 › 系统与App保护覆盖") }
        if #available(macOS 27, *) { return L10n.t("系统设置 › 隐私与安全 › 设备控制和数据访问") }
        return L10n.t("系统设置 › 隐私与安全性 › 辅助功能")
    }

    /// 没授权时怎么补,各处共用。授权过的直接讲删掉再加回来:失效的那条留在列表里、开关亮着,关了再开不管用。
    /// 27.3 起添加时要选放行全部还是只放行挑的几个,点名要哪几家;失效后加回来的只讲放行全部。
    /// `listedAbove`:要哪几家已经列在这段话上面(设置页那一行的副标题),这里不再列一遍(`PermissionBoard.stepsPointAtListAbove`)。
    func steps(_ need: Need, listedAbove: Bool = false) -> String {
        switch AccessibilityAccess.guidance(trusted: trusted, everGranted: everGranted, scoped: AccessibilityAccess.isScoped) {
        case .readd:
            return String(format: L10n.t("授权已失效。请在「%@」中移除旧条目，重新添加当前运行的 Lyrimuse.app，然后重启 Lyrimuse"), settingsPath)
        case .readdWithScope:
            return String(format: L10n.t("授权已失效。请在「%@」中移除旧条目，重新添加当前运行的 Lyrimuse.app，选择「覆盖系统保护」，然后重启 Lyrimuse"), settingsPath)
        case .turnOn:
            return String(format: L10n.t("在「%@」中开启 Lyrimuse。若列表中没有，请通过「+」添加当前运行的 Lyrimuse.app；若已开启但仍无效，请移除旧条目并重新添加，然后重启 Lyrimuse"), settingsPath)
        case .add, .widen: return scopedSteps(need, listedAbove: listedAbove)
        }
    }

    private func scopedSteps(_ need: Need, listedAbove: Bool) -> String {
        let names = names(need)
        if names.isEmpty {
            return String(format: trusted
                ? L10n.t("在「%@」中将 Lyrimuse 改为「覆盖系统保护」。若无法更改，请移除 Lyrimuse 后重新添加")
                : L10n.t("在「%@」中通过「+」添加当前运行的 Lyrimuse.app，并选择「覆盖系统保护」"), settingsPath)
        }
        if listedAbove {
            return String(format: trusted
                ? L10n.t("在「%@」中选择 Lyrimuse，添加上面这些播放器，或改为「覆盖系统保护」")
                : L10n.t("在「%@」中通过「+」添加当前运行的 Lyrimuse.app，选择「覆盖系统保护」，或选择「选取App」并添加上面这些播放器"), settingsPath)
        }
        return L10n.formatNames(trusted
            ? L10n.t("在「%1$@」中选择 Lyrimuse，添加%2$@，或改为「覆盖系统保护」")
            : L10n.t("在「%1$@」中通过「+」添加当前运行的 Lyrimuse.app，选择「覆盖系统保护」，或选择「选取App」并添加%2$@"), settingsPath, names)
    }

    /// 还没放行的那几个 App 的名字;要全部 App 时为空。
    func names(_ need: Need) -> String {
        switch need {
        case let .players(players): return playerNames(missing(players))
        case let .apps(ids):
            return L10n.list(ids.filter { !AccessibilityAccess.allows($0) }.map { id in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                    .map { LocalizedAppName.name(bundleURL: $0, uiLanguage: L10n.current)
                        ?? $0.deletingPathExtension().lastPathComponent } ?? id
            })
        case .everything: return ""
        }
    }

    func iconName(_ players: [PlaybackPlayer]) -> String { missing(players).isEmpty ? "checkmark.circle.fill" : "xmark.circle.fill" }
    func iconColor(_ players: [PlaybackPlayer]) -> Color { missing(players).isEmpty ? .green : .orange }

    /// 「Amazon Music」—— 说明文字里替哪几家要。拼接走 `L10n.list`(按界面语言,见 `SettingsToggleSummary` 头注)。
    func playerNames(_ players: [PlaybackPlayer]) -> String {
        L10n.list(players.map(\.displayName))
    }
}

/// 设置页没授权时那段:怎么补 + 动作。「为什么要这项授权」在行尾的「?」里(`reason`),这里不重复。
struct AccessibilityPermissionGuide: View {
    let need: AccessibilityPermission.Need
    /// 见 `AccessibilityPermission.steps`。
    let listedAbove: Bool
    @ObservedObject private var model = AccessibilityPermission.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.steps(need, listedAbove: listedAbove))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(model.actionTitle) { model.handleAction(need) }
            }
            .padding(.top, 2)
        }
    }

    /// 「为什么要这项授权」那一句,按用途(`PlaybackPlayer.accessibilityUse`)各说一句:读进度的那几家顺带按随机 / 循环键,切模式的按菜单项。
    @MainActor
    static func reason(_ players: [PlaybackPlayer]) -> String {
        let model = AccessibilityPermission.shared
        var lines: [String] = []
        let progress = players.filter { $0.accessibilityUse == .calibratesProgress }
        if !progress.isEmpty {
            lines.append(String(format: L10n.t("%@ 不向系统报告播放进度。授权后，Lyrimuse 将读取其界面上的播放时间进行校准，并在你点按随机或循环按钮时代为操作对应按钮。未授权时仍可使用，但自动连播时进度可能偏差 1～2 秒，且不提供随机和循环按钮"),
                                model.playerNames(progress)))
        }
        let playMode = players.filter { $0.accessibilityUse == .switchesPlayMode }
        if !playMode.isEmpty {
            lines.append(String(format: L10n.t("%@ 未提供脚本接口。授权后，Lyrimuse 将读取并操作其菜单，以控制随机、循环与喜欢；系统媒体焦点被其他 App 占用时，也可暂停、恢复和切换上一首或下一首。未授权时仍可使用，但不提供这些按钮，失去焦点时也无法控制播放。失去焦点时暂不支持跳转进度"),
                                model.playerNames(playMode)))
        }
        let playback = players.filter { $0.accessibilityUse == .controlsPlayback }
        if !playback.isEmpty {
            lines.append(String(format: L10n.t("授权后，Lyrimuse 将读取并操作%@的界面，以显示和切换喜欢状态；系统媒体焦点被其他 App 占用时，也可暂停、恢复和切换上一首或下一首。未授权时仍可显示歌词，但不提供喜欢按钮，失去焦点时也无法控制播放，且暂不支持跳转进度"),
                                model.playerNames(playback)))
        }
        let transport = players.filter { $0.accessibilityUse == .controlsTransport }
        if !transport.isEmpty {
            lines.append(String(format: L10n.t("授权后，系统媒体焦点被其他 App 占用时，Lyrimuse 可通过%@的菜单暂停、恢复和切换上一首或下一首。未授权时仍可显示歌词，但失去焦点时无法控制播放"),
                                model.playerNames(transport)))
        }
        let modeOnly = players.filter { $0.accessibilityUse == .pressesPlayMode }
        if !modeOnly.isEmpty {
            lines.append(String(format: L10n.t("授权后，Lyrimuse 将读取%@的随机和循环状态，并在你点按这两个按钮时代为操作其菜单中的对应项，也可读取和调节其音量；系统媒体焦点被其他 App 占用时，也可暂停、恢复和切换上一首或下一首。未授权时仍可显示歌词，但不提供随机、循环按钮和音量调节，失去焦点时也无法控制播放"),
                                model.playerNames(modeOnly)))
        }
        let refines = players.filter { $0.accessibilityUse == .refinesProgress }
        if !refines.isEmpty {
            lines.append(String(format: L10n.t("%@ 报告的播放进度只精确到秒。授权后，Lyrimuse 将读取其界面上的进度条校准位置、读取播放列表以预先解析即将播放的歌曲，操作其菜单以控制循环，并读取和调节其音量；系统媒体焦点被其他 App 占用时，也可暂停、恢复和切换上一首或下一首。未授权时仍可使用，但拖动进度后歌词可能差半秒左右，不提供循环按钮和音量调节，失去焦点时也无法控制播放"),
                                model.playerNames(refines)))
        }
        let calibrated = players.filter { $0.accessibilityUse == .calibratesAndPressesPlayMode }
        if !calibrated.isEmpty {
            lines.append(String(format: L10n.t("授权后，Lyrimuse 将读取%@的进度条校准播放位置，读取其随机和循环状态，并在你点按这两个按钮时代为操作其菜单中的对应项，也可读取和调节其音量，放网络电台时读取其播放列表核对歌手；系统媒体焦点被其他 App 占用时，也可暂停、恢复和切换上一首或下一首。未授权时仍可显示歌词，但开播后歌词可能差零点几秒，不提供随机、循环按钮和音量调节，失去焦点时也无法控制播放"),
                                model.playerNames(calibrated)))
        }
        let startOnly = players.filter { $0.accessibilityUse == .calibratesAndPressesRepeat }
        if !startOnly.isEmpty {
            lines.append(String(format: L10n.t("授权后，Lyrimuse 将读取%@窗口里的进度条，校准开播后的播放位置；其音乐模式窗口开着时，还可切换循环，并在系统媒体焦点被其他 App 占用时暂停、恢复和切换上一首或下一首。未授权时仍可显示歌词，但开播后歌词可能慢零点几秒，不提供循环按钮，失去焦点时也无法控制播放"),
                                model.playerNames(startOnly)))
        }
        let windowControls = players.filter { $0.accessibilityUse == .adjustsModeAndVolume }
        if !windowControls.isEmpty {
            lines.append(String(format: L10n.t("授权后，Lyrimuse 将读取%@窗口上的随机和循环状态，并在你点按这两个按钮时代为按下对应按钮，也可读取和调节其音量。未授权时仍可显示歌词和控制播放，但不提供随机、循环按钮和音量调节"),
                                model.playerNames(windowControls)))
        }
        let modeKey = players.filter { $0.accessibilityUse == .switchesModeAndTransport }
        if !modeKey.isEmpty {
            lines.append(String(format: L10n.t("授权后，Lyrimuse 将读取%@窗口上的播放模式，并在你点按随机或循环按钮时代为按下其模式按钮，点按喜欢时代为操作其收藏菜单；系统媒体焦点被其他 App 占用时，也可暂停、恢复和切换上一首或下一首。未授权时仍可显示歌词，但不提供随机、循环与喜欢按钮，失去焦点时也无法控制播放"),
                                model.playerNames(modeKey)))
        }
        let playBar = players.filter { $0.accessibilityUse == .pressesPlayBar }
        if !playBar.isEmpty {
            lines.append(String(format: L10n.t("%@ 未提供脚本接口。授权后，你点按随机、循环或喜欢时，Lyrimuse 将代为按下其播放条上的播放顺序与收藏按钮；系统媒体焦点被其他 App 占用时，也可暂停、恢复和切换上一首或下一首。未授权时仍可显示歌词，但不提供随机、循环与喜欢按钮，失去焦点时也无法控制播放"),
                                model.playerNames(playBar)))
        }
        return lines.joined(separator: "\n")
    }
}
