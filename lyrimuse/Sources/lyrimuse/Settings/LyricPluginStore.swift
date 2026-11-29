import AppKit
import LyrimuseCore
import SwiftUI
import UniformTypeIdentifiers

// 「实验室 › 自定义歌词来源」的数据:插件目录、引擎写的状态文件、features 里的开关,以及调 plugin-validate / plugin-test。
// 引擎接口见 09 章「歌词源插件」;界面见 14 章。

/// 设置页上要弹的面板。深链和调试深链设它,列表页用 `.sheet(item:)` 接。
enum LyricPluginSheet: Identifiable, Equatable {
    case add(LyricPluginAddRequest)
    case detail(String)

    var id: String {
        switch self {
        case .add(let request): return "add-" + request.id.uuidString
        case .detail(let id): return "detail-" + id
        }
    }
}

/// 添加 / 更新面板的输入。`validation` 给了就不再调引擎(调试深链造状态用)。
struct LyricPluginAddRequest: Equatable {
    /// 脚本内容从哪来。
    enum Origin: Equatable {
        /// 本机文件:系统选择框选的、「重新确认…」用的目录里那份。`sourceURL` 是核对时要带的安装来源地址(重新确认时才有)。
        case file(URL, sourceURL: String?)
        /// 粘贴地址:面板先出地址输入框,下载到的内容再走跟本机文件一样的核对和确认。
        case address
        /// 检查更新:从这个来源的更新地址取。`feed` 是调试深链给的本机文件,代替下载。
        case update(id: String, feed: URL?)
    }

    let id = UUID()
    var origin: Origin
    var validation: LyricPluginValidation?

    init(origin: Origin, validation: LyricPluginValidation? = nil) {
        self.origin = origin
        self.validation = validation
    }

    init(file: URL, sourceURL: String? = nil, validation: LyricPluginValidation? = nil) {
        self.init(origin: .file(file, sourceURL: sourceURL), validation: validation)
    }

    var isUpdateCheck: Bool {
        if case .update = origin { return true }
        return false
    }
}

/// 面板里下载到(或调试深链喂进来)的一份脚本:内容、给 plugin-validate 读的临时文件、要记进 meta.json 的来源地址。
struct LyricPluginPayload: Equatable {
    var data: Data
    var file: URL
    var sourceURL: String?
}

/// 删除确认的输入:`count` 是它名下有几首歌的歌词,问不到时 nil(不显示「同时清除」)。
struct LyricPluginDeleteRequest: Equatable {
    let id: String
    let name: String
    let count: Int?
}

@MainActor
final class LyricPluginStore: ObservableObject {
    static let shared = LyricPluginStore()

    @Published private(set) var installed: [InstalledLyricPlugin] = []
    @Published private(set) var status: LyricPluginStatusFile?
    @Published private(set) var engineRunning = true
    @Published var pendingSheet: LyricPluginSheet?
    /// 深链要开系统文件选择框:列表页出现后接走。
    @Published var pendingFilePicker = false
    /// 要弹的删除确认:列表页接走后挂在设置窗口上。
    @Published var pendingDelete: LyricPluginDeleteRequest?

    /// 调试深链盖住的状态文件和引擎在不在(`debug/lyric-plugins-status`)。
    var debugStatus: LyricPluginStatusFile? { didSet { refresh() } }
    var debugEngineRunning: Bool? { didSet { refresh() } }
    /// 调试深链给某个来源备好的测试结果(`debug/lyric-plugin-test`):详情面板点「测试」时直接用它。
    @Published var debugTestReports: [String: LyricPluginTestReport] = [:]
    /// 被自动停用、用户刚再打开的来源和打开的时刻:引擎下一遍对账(2 秒内)之前状态文件还写着停用,这期间按开着显示。
    @Published private(set) var resuming: [String: Date] = [:]
    static let resumeGrace: TimeInterval = 10

    private let directory = LyricPluginDirectory.standard

    private init() {}

    func refresh() {
        let list = directory.installed()
        if list != installed { installed = list }
        let file = debugStatus ?? FileIO.read(LyricPluginStatusFile.standardURL).flatMap(LyricPluginStatusFile.decode)
        if file != status { status = file }
        let running = debugEngineRunning ?? (EngineDaemonProbe.daemonPID() != nil)
        if running != engineRunning { engineRunning = running }
        let now = Date()
        let waiting = resuming.filter { now.timeIntervalSince($0.value) < Self.resumeGrace && file?.entry($0.key)?.autoDisabledReason != nil }
        if waiting != resuming { resuming = waiting }
    }

    /// 装着且开着的个数。被自动停用的不算:引擎那头它不占名额。
    var enabledCount: Int { installed.filter { isShownOn($0.id) }.count }

    /// 开着的已到上限:停用的那些开关打不开,新装的默认停用。
    var isAtEnableLimit: Bool { enabledCount >= LyricPluginSource.maxEnabled }

    /// 这一个的开关能不能拨:开着的随时能关,停用的要还有名额。
    func canToggle(_ id: String) -> Bool { isShownOn(id) || !isAtEnableLimit }

    /// 名单里开着、却被引擎自动停用了(连着出错)。用户刚再打开、引擎还没对账的不算。
    func isAutoDisabled(_ id: String) -> Bool {
        isOn(id) && resuming[id] == nil && entry(id)?.autoDisabledReason != nil
    }

    /// 开关显示成开着:名单里开着,而且没被自动停用。
    func isShownOn(_ id: String) -> Bool { isOn(id) && !isAutoDisabled(id) }

    /// 拨一个来源的开关。被自动停用的再打开是恢复(名单里它本来就开着),别的照改名单。
    func toggle(_ id: String, _ on: Bool) {
        if on, isAutoDisabled(id) {
            resume(id)
        } else {
            setOn(id, on)
        }
    }

    /// 恢复一个被自动停用的来源:在它的 meta.json 里记下这一刻,引擎看到内容变了就丢掉停用的记录、重新加载。
    /// 见 14 章决策 260。
    func resume(_ id: String) {
        guard isAutoDisabled(id), canToggle(id), directory.markResumed(id) else { return }
        resuming[id] = Date()
        refresh()
    }

    /// 「添加…」能不能点:只在缺运行组件时不能,装着的个数不限。
    var canAdd: Bool { status?.hostAvailable != false }

    /// 开着且已加载的个数。
    var inUseCount: Int {
        installed.filter { rowState($0).kind == .normal }.count
    }

    /// 总开关。关掉只改 `enabled`,来源名单和插件目录原样留着。
    func setEnabled(_ on: Bool) {
        let features = FeatureSettingsStore.shared
        var setting = features.lyricPlugins ?? LyricPluginsSetting()
        guard setting.enabled != on else { return }
        setting.enabled = on
        features.lyricPlugins = setting
        Task { await features.save() }
    }

    /// 深链 `settings/labs/lyric-plugins[/add|/<id>]` 的子目标。
    func open(_ target: SettingsDeepLink.LyricPluginsTarget) {
        refresh()
        switch target {
        case .list: break
        case .add: pendingFilePicker = true
        case .addAddress: pasteAddress()
        case .detail(let id): pendingSheet = .detail(id)
        }
    }

    /// 开粘贴地址的面板;地址只能由用户在面板里填。
    func pasteAddress() {
        guard canAdd else { return }
        pendingSheet = .add(LyricPluginAddRequest(origin: .address))
    }

    /// 下载脚本用的那一份设置。
    var fetcher: LyricPluginFetcher {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        return LyricPluginFetcher(userAgent: LyricPluginFetcher.userAgent(version: version))
    }

    /// 这个来源有没有地方可以检查更新(清单的 updateURL 或安装来源地址)。
    func canCheckForUpdate(_ plugin: InstalledLyricPlugin) -> Bool {
        LyricPluginUpdate.address(meta: plugin.meta) != nil
    }

    /// 开检查更新的面板。没有更新地址(也没给 `feed`)时不开,返回 false。
    @discardableResult
    func checkForUpdate(_ id: String, feed: URL? = nil) -> Bool {
        guard let plugin = installed.first(where: { $0.id == id }), feed != nil || canCheckForUpdate(plugin) else { return false }
        pendingSheet = .add(LyricPluginAddRequest(origin: .update(id: id, feed: feed)))
        return true
    }

    /// 把一份脚本内容写成临时文件给 plugin-validate 读;面板关掉时 `discard`。
    func scratch(_ data: Data, sourceURL: String?) -> LyricPluginPayload? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyrimuse-plugin-" + UUID().uuidString, isDirectory: true)
        let file = dir.appendingPathComponent(LyricPluginDirectory.scriptName)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            return nil
        }
        return LyricPluginPayload(data: data, file: file, sourceURL: sourceURL)
    }

    func discard(_ payload: LyricPluginPayload?) {
        guard let payload else { return }
        try? FileManager.default.removeItem(at: payload.file.deletingLastPathComponent())
    }

    /// 系统文件选择框只认 .js;选好后开添加面板。挂在设置窗口上,没有窗口时单独弹。
    func chooseFile(force: Bool = false) {
        guard force || canAdd || pendingSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.javaScript]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = L10n.t("选择歌词来源脚本")
        panel.prompt = L10n.t("选择")
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.pendingSheet = .add(LyricPluginAddRequest(file: url))
        }
        if let window = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true }) {
            panel.beginSheetModal(for: window, completionHandler: done)
        } else {
            panel.begin(completionHandler: done)
        }
    }

    /// 没加载、但再确认一次就能用的(脚本被改过、要的权限变多):拿目录里现有的脚本重走一遍更新面板。
    func reconfirm(_ plugin: InstalledLyricPlugin) {
        pendingSheet = .add(LyricPluginAddRequest(file: plugin.scriptURL, sourceURL: plugin.meta?.sourceURL))
    }

    /// 先问引擎它名下有几首,再弹删除确认;`countOverride` 给调试深链造状态用。
    func requestDelete(_ id: String, countOverride: Int? = nil) {
        let name = installed.first { $0.id == id }?.displayName ?? id
        if let countOverride {
            pendingDelete = LyricPluginDeleteRequest(id: id, name: name, count: countOverride)
            return
        }
        Task {
            let count = await songCount(id)
            pendingDelete = LyricPluginDeleteRequest(id: id, name: name, count: count)
        }
    }

    /// 列表页卡顶的那一条提示(哪种情况说哪一条见 `LyricPluginBanner.of`)。
    var banner: LyricPluginBanner? {
        .of(hostAvailable: status?.hostAvailable, enabled: FeatureSettingsStore.shared.lyricPluginsEnabled,
            installed: installed.count, engineRunning: engineRunning)
    }

    /// 一句摘要:实验室卡「来源」行和「歌词 › 来源」卡底的入口行都读它。
    var summary: LyricPluginsSummary {
        .of(enabled: FeatureSettingsStore.shared.lyricPluginsEnabled, installed: installed.count,
            inUse: inUseCount, problems: problemCount)
    }

    func entry(_ id: String) -> LyricPluginStatusFile.Entry? { status?.entry(id) }

    func isOn(_ id: String) -> Bool { FeatureSettingsStore.shared.lyricPlugins?.isOn(id) ?? false }

    func setOn(_ id: String, _ on: Bool) {
        let features = FeatureSettingsStore.shared
        var setting = features.lyricPlugins ?? LyricPluginsSetting()
        setting.setOn(id, on)
        features.lyricPlugins = setting
        Task { await features.save() }
    }

    /// 「顺序优先」列表里此刻该有一行的来源(插件 id,按 id 排):总开关开着、装着、自己的开关在名单里开着。只看设置,
    /// 不等引擎的状态文件:总开关刚打开那几秒状态文件还没写出来,按状态判的话这些行会先出现、等状态到了又变。
    /// 开着却没在用的(被自动停用、没加载)照样占一行,行里写明原因(`priorityListNote`)。
    var priorityListIDs: [String] {
        let features = FeatureSettingsStore.shared
        guard features.lyricPluginsEnabled else { return [] }
        return installed.map(\.id).filter { isOn($0) }.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// 顺序列表里这个来源那一行要不要补一句:开着却没参加匹配时是它的原因(被自动停用、没加载),参加着、状态还不知道时为 nil。
    func priorityListNote(_ id: String, now: Date = Date()) -> String? {
        guard let plugin = installed.first(where: { $0.id == id }) else { return nil }
        switch rowState(plugin, now: now).kind {
        case .autoDisabled(let text), .problem(let text): return text
        default: return nil
        }
    }

    /// 用户有没有把这个来源声明成独立来源(详情面板里的开关)。
    func isIndependent(_ id: String) -> Bool { FeatureSettingsStore.shared.lyricPlugins?.isIndependent(id) ?? false }

    /// 改「独立来源」的声明。只动设置里的名单:开没开、脚本文件都不碰,更新脚本、重新确认权限之后照旧。
    func setIndependent(_ id: String, _ on: Bool) {
        let features = FeatureSettingsStore.shared
        var setting = features.lyricPlugins ?? LyricPluginsSetting()
        guard setting.isIndependent(id) != on else { return }
        setting.setIndependent(id, on)
        features.lyricPlugins = setting
        Task { await features.save() }
    }

    func rowState(_ plugin: InstalledLyricPlugin, now: Date = Date()) -> LyricPluginRowState {
        let on = isOn(plugin.id)
        let entry = resuming[plugin.id] == nil ? entry(plugin.id) : nil
        var state = LyricPluginRowState.of(on: on, entry: entry, now: now, enableBlocked: !on && isAtEnableLimit)
        if state.isAutoDisabled, isAtEnableLimit { state.kind = .enableBlocked }
        return state
    }

    /// 有问题的个数:开着却没加载、或进程出了问题在退避的。
    var problemCount: Int {
        installed.filter { rowState($0).isProblem }.count
    }

    // MARK: - 安装、删除

    /// 装上 `script`:新装的开着(开着的已到上限时停用),更新的保持原来的开关;总开关一并打开。`sourceURL` 是粘贴地址装的
    /// 那个地址,nil 时已装的沿用原来记的。检查更新装的(`fromUpdateCheck`)两级开关都不动。
    func install(script: Data, validation: LyricPluginValidation, sourceURL: String? = nil, fromUpdateCheck: Bool = false) throws {
        let plugin = try directory.install(script: script, validation: validation, sourceURL: sourceURL)
        LyricPluginNameTable.shared.invalidate()
        defer { refresh() }
        guard !fromUpdateCheck else { return }
        let features = FeatureSettingsStore.shared
        var setting = features.lyricPlugins ?? LyricPluginsSetting()
        let wasInstalled = installed.contains { $0.id == plugin.id }
        if !wasInstalled { setting.setOn(plugin.id, !isAtEnableLimit) }
        setting.enabled = true
        features.lyricPlugins = setting
        Task { await features.save() }
    }

    /// 从名单里去掉、删整个目录,再让引擎收尾(要先去掉登记,引擎才肯做):`purge` 为真时清掉它名下的歌词,否则歌词留着、
    /// 只去掉从它自报的歌手署名学到的东西。引擎合并歌手榜用的别名也是从这些署名推的,所以歌手榜跟着标成过期。
    func remove(_ id: String, purge: Bool) async {
        let features = FeatureSettingsStore.shared
        let ranked = features.lyricsPriorityOrder.contains(.plugin(id))
        if var setting = features.lyricPlugins, setting.isOn(id) || setting.isIndependent(id) || ranked {
            setting.setOn(id, false)
            setting.setIndependent(id, false)
            features.lyricPlugins = setting
            features.lyricsPriorityOrder.removeAll { $0 == .plugin(id) }
            await features.save()
        }
        try? directory.remove(id)
        LyricPluginNameTable.shared.invalidate()
        refresh()
        let op = purge ? "purge_plugin_source" : "forget_plugin_source"
        _ = await EnrichEditChannel.send(op, ["source": LyricPluginSource.sourceName(id: id)])
        LastfmStatsService.shared.mergedArtistChartsWentStale()
    }

    /// 它名下有几首歌的歌词;问不到引擎时 nil。
    func songCount(_ id: String) async -> Int? {
        let result = await EnrichEditChannel.send("count_plugin_source", ["source": LyricPluginSource.sourceName(id: id)])
        return result.ok ? result.changed : nil
    }

    func revealInFinder(_ plugin: InstalledLyricPlugin) {
        NSWorkspace.shared.activateFileViewerSelecting([plugin.scriptURL])
    }
}

/// 这会儿开着的自定义来源的来源名(plugin:<id>),按显示名排:总开关开着、名单里开着、目录里装着、没被引擎自动停用的。
/// 搜索候选的「歌词源可用情况」把它们接在内置源后面。
@MainActor
func activeLyricPluginSourceNames() -> [String] {
    let features = FeatureSettingsStore.shared
    guard features.lyricPluginsEnabled, let setting = features.lyricPlugins else { return [] }
    let names = LyricPluginNameTable.shared.names
    let autoDisabled = LyricPluginAutoDisabledTable.shared.ids
    return setting.pluginIDs.filter { names[$0] != nil && !autoDisabled.contains($0) }
        .sorted { (names[$0] ?? $0).localizedCaseInsensitiveCompare(names[$1] ?? $1) == .orderedAscending }
        .map(LyricPluginSource.sourceName(id:))
}

extension LyricPluginBanner {
    var text: String {
        switch self {
        case .hostUnavailable: return L10n.t("当前版本的 Lyrimuse 缺少脚本运行组件，自定义来源暂不可用")
        case .switchedOff: return L10n.t("自定义歌词来源未开启")
        case .engineNotRunning: return L10n.t("歌词引擎未运行，无法读取来源状态")
        }
    }
}

// MARK: - 一行的状态

/// 来源行副标题、详情面板「状态」行用的那一句。
struct LyricPluginRowState: Equatable {
    enum Kind: Equatable {
        /// 正常,副标题写主机和能提供的类别。
        case normal
        case disabled
        /// 停用,且开着的已到上限、开关打不开。
        case enableBlocked
        /// 没加载或进程出了问题。
        case problem(String)
        /// 连着出错被引擎自动停用,等用户再打开开关;带那一句说明。
        case autoDisabled(String)
        /// 状态还不知道(引擎还没写状态文件)。
        case unknown
    }

    var kind: Kind
    /// 没加载的原因代码 / 进程死因,详情面板里原样列出。
    var code: String?
    var detail: String?
    /// 退避到什么时候,行里走倒计时。
    var retryAt: Date?
    /// 改过文件、要的权限变多:「重新确认…」能修。
    var fixable = false
    /// 出错为红,其余问题为橙。
    var severe = false

    var isProblem: Bool {
        switch kind {
        case .problem, .autoDisabled: return true
        default: return false
        }
    }
    var isLoaded: Bool { kind == .normal }
    var isAutoDisabled: Bool { if case .autoDisabled = kind { return true } else { return false } }
    var isOff: Bool { kind == .disabled || kind == .enableBlocked || isAutoDisabled }

    static func of(on: Bool, entry: LyricPluginStatusFile.Entry?, now: Date, enableBlocked: Bool = false) -> LyricPluginRowState {
        if !on { return LyricPluginRowState(kind: enableBlocked ? .enableBlocked : .disabled) }
        guard let entry else { return LyricPluginRowState(kind: .unknown) }
        if !entry.isLoaded {
            let reason = entry.reason ?? ""
            if reason == "disabled" { return LyricPluginRowState(kind: .disabled) }
            if let why = entry.autoDisabledReason {
                return LyricPluginRowState(kind: .autoDisabled(autoDisabledText(why)), code: reason, detail: entry.detail)
            }
            var state = LyricPluginRowState(kind: .problem(notLoadedText(reason)), code: reason, detail: entry.detail)
            state.fixable = reason == "sha256_mismatch" || reason.hasPrefix("wider_")
            state.severe = !state.fixable && reason != "api_version" && reason != "over_limit"
            return state
        }
        guard let host = entry.host else { return LyricPluginRowState(kind: .normal) }
        let retry = host.retryAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }.flatMap { $0 > now ? $0 : nil }
        if let loadError = host.loadError, !loadError.isEmpty {
            return LyricPluginRowState(kind: .problem(loadErrorText(loadError)), code: loadError, detail: entry.detail, retryAt: retry, severe: true)
        }
        if let end = host.lastEnd, !host.running, let text = endText(end.reason) {
            let severe = end.reason.hasPrefix("sandbox_")
            return LyricPluginRowState(kind: .problem(text), code: end.reason, detail: "exit code \(end.exitCode)", retryAt: retry, severe: severe)
        }
        return LyricPluginRowState(kind: .normal)
    }

    static func notLoadedText(_ reason: String) -> String {
        switch reason {
        case "sha256_mismatch": return L10n.t("脚本文件已被修改，未加载")
        case "wider_hosts", "wider_limits", "wider_rounds", "wider_external_ids", "wider_peer_ids": return L10n.t("脚本申请的权限超出已确认的范围，未加载")
        case "api_version": return L10n.t("脚本接口已更新，需等待脚本适配")
        case "manifest_invalid": return L10n.t("当前版本的 Lyrimuse 无法识别此脚本的清单，未加载")
        case "dir_name", "unreadable", "meta_missing", "meta_invalid", "id_mismatch": return L10n.t("安装文件不完整，请删除后重新添加")
        case "over_limit": return String(format: L10n.plural("已超过同时启用上限（%@ 个），未加载", count: LyricPluginSource.maxEnabled),
                                         LyricPluginSource.maxEnabled.formatted())
        default: return L10n.t("无法注册此来源")
        }
    }

    /// 自动停用的那一句,按引擎给的原因(`errors` / `memory`);不认识的原因按连续出错说。
    static func autoDisabledText(_ reason: String) -> String {
        reason == "memory" ? L10n.t("已自动停用：内存占用过高") : L10n.t("已自动停用：连续出错")
    }

    static func loadErrorText(_ code: String) -> String {
        switch code {
        case "SYNTAX_ERROR": return L10n.t("脚本无法加载：语法错误")
        case "BAD_EXPORTS": return L10n.t("脚本无法加载：未导出 lyrics.search")
        default: return L10n.t("脚本无法加载：初始化出错")
        }
    }

    /// 进程死因;引擎让它收尾、它自己正常退出的不算问题,返回 nil。
    static func endText(_ reason: String) -> String? {
        switch reason {
        case "stopped", "exited": return nil
        case "unresponsive_script", "heartbeat_lost", "protocol_killed": return L10n.t("脚本无响应，已停止")
        case "memory_exceeded", "memory_killed": return L10n.t("脚本内存占用过高，已停止")
        case "launch_failed", "handshake_failed": return L10n.t("脚本进程启动失败")
        case "sandbox_not_applied", "sandbox_self_check_failed", "sandbox_unverified": return L10n.t("无法在沙箱中运行，出于安全考虑未加载")
        case "load_failed": return L10n.t("脚本无法加载：初始化出错")
        default: return L10n.t("脚本进程意外退出")
        }
    }

    /// 「N 秒后重试」「N 分钟后重试」。
    static func retryText(until: Date, now: Date) -> String? {
        let left = Int(until.timeIntervalSince(now).rounded(.up))
        guard left > 0 else { return nil }
        if left < 60 { return String(format: L10n.t("%@ 秒后重试"), left.formatted()) }
        let minutes = (left + 59) / 60
        return String(format: L10n.t("%@ 分钟后重试"), minutes.formatted())
    }
}

// MARK: - 文案

enum LyricPluginText {
    /// 添加面板勾选框上面那三句(方案 3.3)。第二句列的是引擎交给脚本的查询内容(`pluginWireQuery`),那边加减字段这里跟着改。
    static var consentLines: [String] {
        [L10n.t("此脚本并非由 Lyrimuse 提供，也未经 Lyrimuse 审核"),
         L10n.t("查询歌词时，歌曲的名称、歌手、专辑、时长、ISRC 及语言信息将发送至以上主机"),
         L10n.t("请确认你有权使用此脚本及其访问的服务")]
    }

    /// 能提供的类别,按清单里的次序。
    static func provides(_ items: [String]) -> String {
        items.compactMap(provide).joined(separator: L10n.t("、"))
    }

    static func provide(_ item: String) -> String? {
        switch item {
        case "word": return L10n.t("逐字")
        case "line": return L10n.t("逐行")
        case "plain": return L10n.t("纯文本")
        case "translation": return L10n.t("译文")
        case "romanization": return L10n.t("罗马字")
        case "instrumental": return L10n.t("纯音乐")
        case "background": return L10n.t("背景和声")
        case "duet": return L10n.t("对唱")
        case "songwriters": return L10n.t("词曲作者")
        default: return nil
        }
    }

    /// 主机显示成去掉协议的写法;`http://` 的原样留着,让人看得出是明文。
    static func host(_ rule: String) -> String {
        rule.hasPrefix("https://") ? String(rule.dropFirst("https://".count)) : rule
    }

    /// 来源行副标题:第一个主机(多个时加「等」不写,主机本身就够认)+ 能提供的类别。
    static func subtitle(_ plugin: InstalledLyricPlugin) -> String {
        let hosts = plugin.meta?.hosts.map(LyricPluginSource.hostLabel) ?? []
        let provides = provides(plugin.meta?.provides ?? [])
        return [hosts.first ?? "", provides].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 调高了的限额,一项一句。
    static func raisedLimits(_ names: [String], limits: [String: JSONValue]?) -> [String] {
        names.compactMap { name in
            guard let value = limits?[name], let number = value.numberValue else { return nil }
            switch name {
            case "maxResponseBytes":
                return String(format: L10n.t("单次响应上限 %@"), ByteCountFormatter.string(fromByteCount: Int64(number), countStyle: .binary))
            case "maxRequestsPerCall":
                return String(format: L10n.plural("每次查询最多 %@ 个请求", count: Int(number)), Int(number).formatted())
            case "fetchTop":
                return String(format: L10n.plural("每次查询最多获取 %@ 份歌词", count: Int(number)), Int(number).formatted())
            default: return nil
            }
        }
    }

    static func shortHash(_ sha: String) -> String {
        guard sha.count > 12 else { return sha }
        return "sha256 " + sha.prefix(4) + "…" + sha.suffix(4)
    }

    /// 下载没成的那一句。
    static func fetchFailure(_ failure: LyricPluginFetchFailure) -> String {
        switch failure {
        case .notHTTPS: return L10n.t("地址须以 https:// 开头")
        case .malformed: return L10n.t("地址无效")
        case .redirectedElsewhere: return L10n.t("此地址跳转到了其他主机")
        case .tooLarge:
            return String(format: L10n.t("文件大小超过 %@"), ByteCountFormatter.string(fromByteCount: Int64(LyricPluginFetcher.maxBytes), countStyle: .binary))
        case .unreachable: return L10n.t("无法连接到此地址")
        case .status(let code): return String(format: L10n.t("服务器返回了错误（%@）"), String(code))
        }
    }

    /// 更新比确认过的多要了什么,一项一句。
    static func updateDiff(_ diff: LyricPluginUpdateDiff, manifest: LyricPluginManifest) -> [String] {
        var lines: [String] = []
        let separator = L10n.t("、")
        if !diff.addedHosts.isEmpty {
            lines.append(String(format: L10n.t("访问更多主机：%@"), diff.addedHosts.map(host).joined(separator: separator)))
        }
        if !diff.addedProvides.isEmpty {
            lines.append(String(format: L10n.t("提供更多歌词类型：%@"), provides(diff.addedProvides)))
        }
        if !diff.raisedLimits.isEmpty {
            var limits = raisedLimits(diff.raisedLimits, limits: manifest.limits)
            if diff.raisedLimits.contains("ratePerSec") { limits.append(L10n.t("更高的请求频率")) }
            lines.append(String(format: L10n.t("提高限额：%@"), limits.joined(separator: " · ")))
        }
        if diff.roundsWidened { lines.append(L10n.t("不再仅限播放和搜索歌词时使用")) }
        if !diff.addedExternalIds.isEmpty {
            lines.append(String(format: L10n.t("接收更多曲目 ID：%@"), diff.addedExternalIds.joined(separator: ", ")))
        }
        if !diff.addedPeerIds.isEmpty {
            lines.append(String(format: L10n.t("接收更多其他来源的 ID：%@"), diff.addedPeerIds.joined(separator: ", ")))
        }
        return lines
    }

    static func limitHit(_ name: String) -> String {
        switch name {
        case "requestsPerCall": return L10n.t("单次查询请求数")
        case "inFlightHostRequests", "inFlightCalls": return L10n.t("并发请求数")
        case "responseBytes", "lineBytes": return L10n.t("响应大小")
        case "storageQuota": return L10n.t("存储空间")
        case "rate": return L10n.t("请求频率")
        case "budget": return L10n.t("每小时额度")
        case "cooldown": return L10n.t("冷却")
        default: return name
        }
    }
}

extension LyricPluginSource {
    /// 主机名单里一项在界面上的写法。
    static func hostLabel(_ rule: String) -> String { LyricPluginText.host(rule) }
}

// MARK: - 调引擎

/// plugin-validate / plugin-test 一律在后台跑,输出不写日志、不进诊断包和遥测。
enum LyricPluginEngine {
    static let validateTimeout: TimeInterval = 30
    static let testTimeout: TimeInterval = 60

    enum Failure: Error, Equatable {
        /// 进程没起来或输出读不懂。
        case couldNotRun
    }

    /// `sourceURL` 是这份内容的安装来源地址(下载来的、或装着的那份记的):清单的 updateURL 可以指向它的主机。
    static func validate(_ file: URL, sourceURL: String? = nil) async -> Result<LyricPluginValidation, Failure> {
        await Task.detached(priority: .userInitiated) {
            var args = ["plugin-validate"]
            if let sourceURL, !sourceURL.isEmpty { args += ["--source-url", sourceURL] }
            args.append(file.path)
            guard let result = ProcessRunner.run(LyrimusePaths.bundledEnginePath, args,
                                                 timeout: validateTimeout, environment: LyrimusePaths.engineProcessEnvironment()),
                  !result.timedOut, let validation = LyricPluginValidation.decode(result.stdout) else { return .failure(.couldNotRun) }
            return .success(validation)
        }.value
    }

    static func test(id: String, title: String, artist: String) async -> Result<LyricPluginTestReport, Failure> {
        await Task.detached(priority: .userInitiated) {
            var args = ["plugin-test", id, "--title", title]
            if !artist.isEmpty { args += ["--artist", artist] }
            guard let result = ProcessRunner.run(LyrimusePaths.bundledEnginePath, args,
                                                 timeout: testTimeout, environment: LyrimusePaths.engineProcessEnvironment()),
                  !result.timedOut, let report = LyricPluginTestReport.decode(result.stdout) else { return .failure(.couldNotRun) }
            return .success(report)
        }.value
    }
}
