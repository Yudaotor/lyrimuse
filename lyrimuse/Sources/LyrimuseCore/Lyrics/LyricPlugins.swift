import CryptoKit
import Foundation
import LyrimuseCoreBase

/// 任意 JSON 值。`lyric_plugins` 这一项整段按它存,App 不认识的子键、不是对象的写法都原样写回。
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let v = try? c.decode(Bool.self) { self = .bool(v); return }
        if let v = try? c.decode(Int64.self) { self = .int(v); return }
        if let v = try? c.decode(Double.self) { self = .double(v); return }
        if let v = try? c.decode(String.self) { self = .string(v); return }
        if let v = try? c.decode([JSONValue].self) { self = .array(v); return }
        self = .object(try c.decode([String: JSONValue].self))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let v) = self { return v }
        return nil
    }
}

/// features 文件里的 `lyric_plugins`:`{"plugins": [开着的插件 id…], "independent": [独立来源的插件 id…],
/// "auto_update_check": false}`。没有整套功能的总开关:`plugins` 里有项就是有来源开着。引擎的解法(features.go
/// resolveLyricPlugins):键缺失、不是对象都算一个都没开;plugins、independent 里不是字符串的项丢掉;auto_update_check
/// 引擎不读。整段原样保留,只改这三个子键;别的子键和写法不动,唯一例外是 `retiredMasterKey`。
public struct LyricPluginsSetting: Codable, Equatable, Sendable {
    public var raw: JSONValue

    public init(raw: JSONValue = .object([:])) { self.raw = raw }

    public init(from decoder: Decoder) throws { raw = try JSONValue(from: decoder) }
    public func encode(to encoder: Encoder) throws { try raw.encode(to: encoder) }

    /// 两侧都不读的旧键:App 改这一项的任何子键时顺手去掉,不改时原样留着。
    public static let retiredMasterKey = "enabled"

    /// 有没有开着的插件(名单非空)。
    public var anyOn: Bool { !pluginIDs.isEmpty }

    /// 开着的插件 id(plugins 里的非空字符串,保持原顺序、去重)。
    public var pluginIDs: [String] {
        get { idList("plugins") }
        set { setKey("plugins", .array(newValue.map(JSONValue.string))) }
    }

    public func isOn(_ id: String) -> Bool { pluginIDs.contains(id) }

    public mutating func setOn(_ id: String, _ on: Bool) {
        var ids = pluginIDs.filter { $0 != id }
        if on { ids.append(id) }
        pluginIDs = ids
    }

    /// 用户声明成「独立来源」的插件 id(independent 里的非空字符串,保持原顺序、去重)。跟开没开是两回事:停用、更新脚本
    /// 都不动它,移除来源时才去掉。引擎只在这里读这份声明,脚本和清单写不了它。
    public var independentIDs: [String] {
        get { idList("independent") }
        set {
            // 一个都没有时不留空数组:没碰过这个开关的文件写回去跟原来一样。
            if newValue.isEmpty { removeKey("independent") } else { setKey("independent", .array(newValue.map(JSONValue.string))) }
        }
    }

    public func isIndependent(_ id: String) -> Bool { independentIDs.contains(id) }

    /// 「自动检查更新」:默认开,只有 `auto_update_check` 恰好是 false 才算关。App 自己用的开关,引擎不读。
    public var autoUpdateCheck: Bool {
        get {
            if case .bool(false)? = raw.objectValue?["auto_update_check"] { return false }
            return true
        }
        // 开着时不留这个键:没碰过这个开关的文件写回去跟原来一样。
        set { if newValue { removeKey("auto_update_check") } else { setKey("auto_update_check", .bool(false)) } }
    }

    /// 一个子键都没有(整段是空对象):写回时可以把 `lyric_plugins` 整个去掉。
    public var isEmpty: Bool { raw.objectValue?.isEmpty == true }

    public mutating func setIndependent(_ id: String, _ on: Bool) {
        var ids = independentIDs.filter { $0 != id }
        if on { ids.append(id) }
        independentIDs = ids
    }

    private func idList(_ key: String) -> [String] {
        guard case .array(let items)? = raw.objectValue?[key] else { return [] }
        var seen = Set<String>()
        return items.compactMap { item in
            guard case .string(let id) = item, !id.isEmpty, seen.insert(id).inserted else { return nil }
            return id
        }
    }

    private mutating func removeKey(_ key: String) {
        guard var object = raw.objectValue, object[key] != nil else { return }
        object[key] = nil
        object[Self.retiredMasterKey] = nil
        raw = .object(object)
    }

    /// 不是对象时换成对象再写:引擎本来就把它当一个都没开,改写前没有可保留的子键。
    private mutating func setKey(_ key: String, _ value: JSONValue) {
        var object = raw.objectValue ?? [:]
        object[key] = value
        object[Self.retiredMasterKey] = nil
        raw = .object(object)
    }
}

/// `plugin:<id>` 这种来源名。
public enum LyricPluginSource {
    public static let prefix = "plugin:"
    /// 遥测、诊断包里自定义来源一律记成这个名字。
    public static let anonymousName = "plugin"
    /// 同时开着的插件个数上限(引擎 pluginMaxLoaded),停用的不占名额;装着的个数不限。
    public static let maxEnabled = 10

    public static func isPlugin(_ source: String) -> Bool { source.hasPrefix(prefix) }

    public static func pluginID(_ source: String) -> String? {
        guard isPlugin(source) else { return nil }
        let id = String(source.dropFirst(prefix.count))
        return id.isEmpty ? nil : id
    }

    public static func sourceName(id: String) -> String { prefix + id }

    /// 插件 id 的写法,跟引擎 pluginmanifest.go 的 pluginIDRe 一致:小写的反向域名(至少一个点),最长 100 个字符。
    public static func isValidID(_ id: String) -> Bool {
        id.count <= 100 && id.range(of: idPattern, options: .regularExpression) != nil
    }

    static let idPattern = #"^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$"#

    /// 来源名怎么显示:插件来源显示插件自己的名字,不认识的 id(已删掉)显示 `deletedLabel`;
    /// 名字是空串时回落显示 id。不是插件来源返回 nil。
    public static func displayName(_ source: String, names: [String: String], deletedLabel: String) -> String? {
        guard let id = pluginID(source) else { return isPlugin(source) ? deletedLabel : nil }
        guard let name = names[id] else { return deletedLabel }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }
}

/// 「顺序优先」顺序表(`lyrics_source_order`)里自定义歌词来源那几项的排法。表里存的是来源名 `plugin:<id>`,引擎
/// (`priorityTiers`)照表里的位置取用登记着的来源,没排进表里的接在表后面、按登记的先后(= 插件目录名的先后)。
public enum LyricPluginPriority {
    /// 把还没排进表里的来源接在表的末尾:`order` 里已有的不动,`sources` 里不在表里的按来源名排好接在最后,
    /// 跟引擎对没排进表里的来源的先后一致。
    public static func appendingMissing(_ order: [String], sources: [String]) -> [String] {
        let known = Set(order)
        var seen = Set<String>()
        let missing = sources.filter { !known.contains($0) && seen.insert($0).inserted }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        return order + missing
    }

    /// 表里去掉一个来源(移除来源时)。
    public static func removing(_ order: [String], source: String) -> [String] {
        order.filter { $0 != source }
    }
}

/// 已装插件 id → 显示名,给不在主线程的来源名显示函数读。读的时候距上次读目录超过 `maxAge` 秒就重读一遍;
/// App 装、删、改完插件调 `invalidate()`,下一次读当场重读。
public final class LyricPluginNameTable: @unchecked Sendable {
    public static let shared = LyricPluginNameTable { LyricPluginDirectory.standard.names() }

    public static let maxAge: TimeInterval = 3

    private let lock = NSLock()
    private let loader: () -> [String: String]
    private var table: [String: String] = [:]
    private var loadedAt: Date?

    public init(loader: @escaping () -> [String: String]) { self.loader = loader }

    public var names: [String: String] {
        lock.lock(); defer { lock.unlock() }
        if let loadedAt, Date().timeIntervalSince(loadedAt) < Self.maxAge { return table }
        table = loader()
        loadedAt = Date()
        return table
    }

    public func invalidate() {
        lock.lock(); defer { lock.unlock() }
        loadedAt = nil
    }
}

// MARK: - 《编写说明》

/// 仓库里给脚本作者的《编写说明》在 GitHub 上的地址。只有中英两份:界面是简体或繁体开中文那份,其余语言开英文那份。
public enum LyricPluginGuideLink {
    public static let englishPath = "docs/plugins/README.md"
    public static let chinesePath = "docs/plugins/README.zh-CN.md"

    /// `language` 是 `L10n.current` 的取值;认不出的值当英文。
    public static func url(language: String) -> URL {
        let path = language.lowercased().hasPrefix("zh") ? chinesePath : englishPath
        return URL(string: LegalNoticeLinks.repo + "/blob/main/" + path)!
    }
}

// MARK: - 来源图标的首字和颜色

/// 来源图标(列表行、详情面板抬头、更新面板抬头)写哪个字、用哪种颜色,见 14 章决策 290。
public enum LyricPluginMonogram {
    /// 七种颜色(下端, 上端):蓝、靛、粉红、橙、绿、青、棕。不含紫(功能位置的花括号用它)和灰(读着像停用)。
    public static let palette: [(tint: UInt32, top: UInt32)] = [
        (0x0A7CF5, 0x1A8CFF), (0x5856E0, 0x6D6BEE), (0xF52A52, 0xFF4268), (0xFF9100, 0xFFA21F),
        (0x2DB84D, 0x40C860), (0x2AAEC2, 0x3FBFD0), (0xA2845E, 0xB09470),
    ]

    /// 名字里第一个字母或数字,开头的 emoji、符号、空白跳过;拉丁字母转大写,中日韩取第一个字。
    /// 一个都没有时是 nil,图标退回花括号。转大写会变成两个字的(ß → SS)保留原字。
    public static func letter(_ name: String) -> String? {
        guard let ch = name.first(where: { $0.isLetter || $0.isNumber }) else { return nil }
        let upper = String(ch).uppercased()
        return upper.count == 1 ? upper : String(ch)
    }

    /// 按来源 id 取色:FNV-1a 32 位哈希对色数取余,跨进程、跨版本稳定。别换成 `hashValue`,它每次启动都不一样。
    public static func colorIndex(_ id: String) -> Int {
        var hash: UInt32 = 0x811C_9DC5
        for byte in id.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return Int(hash % UInt32(palette.count))
    }
}

// MARK: - 插件目录(引擎 pluginstore.go:<数据目录>/plugins/<id>/plugin.js + meta.json)

/// 装着的一个插件。meta.json 读不出来时 `meta` 是 nil(引擎那边会报 meta_missing / meta_invalid)。
public struct InstalledLyricPlugin: Equatable, Sendable, Identifiable {
    public var id: String
    public var meta: LyricPluginMeta?
    public var directory: URL

    public init(id: String, meta: LyricPluginMeta?, directory: URL) {
        self.id = id
        self.meta = meta
        self.directory = directory
    }

    /// 名字读不到时显示 id。
    public var displayName: String {
        let name = meta?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? id : name
    }

    public var scriptURL: URL { directory.appendingPathComponent(LyricPluginDirectory.scriptName) }
}

public enum LyricPluginInstallError: Error, Equatable {
    /// 校验没过、没有清单或 id 不合规:不该走到安装这一步。
    case notValidated
    /// 文件内容跟校验时的不一样(校验之后被改过)。
    case checksumMismatch
    /// 签名过不去:签名不对,或者公钥不是这个来源第一次安装时记下的那一把。
    case signatureRejected(LyricPluginSigning.Reason)
}

/// `plugins/` 目录的读写。安装先写进同一卷上的 `plugins-staging/`,核对校验值后整个目录换进去,
/// 引擎每次重扫看到的要么是旧的一份、要么是新的一份;换之前哪一步失败,装着的那份原样不动。
public struct LyricPluginDirectory: Sendable {
    public static let scriptName = "plugin.js"
    public static let metaName = "meta.json"

    public let root: URL

    public init(root: URL) { self.root = root }

    public static var standard: LyricPluginDirectory { LyricPluginDirectory(root: LyrimusePaths.configFile("plugins")) }

    private var staging: URL { root.deletingLastPathComponent().appendingPathComponent("plugins-staging") }

    public func directory(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    /// 子目录名是合规 id 的那些,按显示名排序(不分大小写),同名按 id。
    public func installed() -> [InstalledLyricPlugin] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let plugins = names.filter(LyricPluginSource.isValidID).compactMap { id -> InstalledLyricPlugin? in
            let dir = directory(id)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return nil }
            let meta = FileIO.read(dir.appendingPathComponent(Self.metaName)).flatMap(LyricPluginMeta.decode)
            return InstalledLyricPlugin(id: id, meta: meta, directory: dir)
        }
        return plugins.sorted {
            let order = $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    public func plugin(_ id: String) -> InstalledLyricPlugin? { installed().first { $0.id == id } }

    /// id → 显示名。
    public func names() -> [String: String] {
        Dictionary(installed().map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
    }

    /// 装上(或换成)`script`。`validation` 是这份文件的 plugin-validate 结果。`sourceURL` 是这份内容的安装来源地址,
    /// nil 时同 id 已装的沿用原来记的(本机文件新装的是空串)。同 id 已装时保留原来的添加时间,目录里引擎自己写的
    /// 文件(`storage.json` 这些)一并带到新目录。清单带 `publicKey` 的要验签名;同 id 已装、记着公钥的,新内容必须是
    /// 同一把钥签的(`LyricPluginSigning.check`),过不去就不装。验过的公钥记进 meta.json。
    @discardableResult
    public func install(script: Data, validation: LyricPluginValidation, sourceURL: String? = nil,
                        now: Date = Date()) throws -> InstalledLyricPlugin {
        guard validation.ok, let manifest = validation.manifest, LyricPluginSource.isValidID(manifest.id),
              let expected = validation.sha256 else { throw LyricPluginInstallError.notValidated }
        let actual = SHA256.hash(data: script).map { String(format: "%02x", $0) }.joined()
        guard actual == expected.lowercased() else { throw LyricPluginInstallError.checksumMismatch }

        let fm = FileManager.default
        let dest = directory(manifest.id)
        let previous = FileIO.read(dest.appendingPathComponent(Self.metaName)).flatMap(LyricPluginMeta.decode)
        if case .rejected(let reason) = LyricPluginSigning.check(script: script, manifestKey: manifest.publicKey, pinnedKey: previous?.publicKey) {
            throw LyricPluginInstallError.signatureRejected(reason)
        }
        var meta = LyricPluginMeta(validation: validation, installedAt: now)
        if let kept = previous?.installedAt { meta.installedAt = kept }
        meta.sourceURL = sourceURL ?? previous?.sourceURL ?? ""

        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let temp = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        try script.write(to: temp.appendingPathComponent(Self.scriptName), options: .atomic)
        try meta.encoded().write(to: temp.appendingPathComponent(Self.metaName), options: .atomic)
        if fm.fileExists(atPath: dest.path) {
            try carryOver(from: dest, to: temp)
            _ = try fm.replaceItemAt(dest, withItemAt: temp, backupItemName: nil, options: [])
        } else {
            try fm.moveItem(at: temp, to: dest)
        }
        return InstalledLyricPlugin(id: manifest.id, meta: meta, directory: dest)
    }

    /// 换目录之前把旧目录里脚本和 meta.json 以外的普通文件拷进新目录(引擎写的 `storage.json` 和它的坏文件留底);
    /// 锁文件不带,引擎用到时自己建。
    private func carryOver(from old: URL, to new: URL) throws {
        let fm = FileManager.default
        for name in try fm.contentsOfDirectory(atPath: old.path) where !Self.replacedOnInstall.contains(name) && !name.hasSuffix(".lock") {
            let source = old.appendingPathComponent(name)
            let values = try source.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            try fm.copyItem(at: source, to: new.appendingPathComponent(name))
        }
    }

    private static let replacedOnInstall: Set<String> = [scriptName, metaName]

    /// 用户把被自动停用的来源再打开:往它的 meta.json 里记下这一刻(`resumedAt`),别的键原样。写成了返回 true。
    @discardableResult
    public func markResumed(_ id: String, now: Date = Date()) -> Bool {
        guard LyricPluginSource.isValidID(id) else { return false }
        let file = directory(id).appendingPathComponent(Self.metaName)
        guard var meta = FileIO.read(file).flatMap(LyricPluginMeta.decode) else { return false }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        meta.resumedAt = formatter.string(from: now)
        guard let data = try? meta.encoded() else { return false }
        do {
            try data.write(to: file, options: .atomic)
        } catch {
            return false
        }
        return true
    }

    /// 整个目录删掉:先挪出 `plugins/` 再删,引擎重扫不会看到删了一半的目录。不存在不算错。
    public func remove(_ id: String) throws {
        guard LyricPluginSource.isValidID(id) else { return }
        let fm = FileManager.default
        let dir = directory(id)
        guard fm.fileExists(atPath: dir.path) else { return }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let doomed = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.moveItem(at: dir, to: doomed)
        try fm.removeItem(at: doomed)
    }
}

// MARK: - 状态文件(引擎 pluginloader.go pluginStatusFile)

/// `lyrimuse-lyric-plugins-status.json`:只有常驻引擎写,只在有开着的来源时存在。
public struct LyricPluginStatusFile: Codable, Equatable, Sendable {
    public var updatedAt: Int64
    public var pid: Int32
    public var hostAvailable: Bool
    public var plugins: [Entry]

    public struct Entry: Codable, Equatable, Sendable {
        public var id: String
        /// "loaded" 或 "not_loaded"。
        public var state: String
        public var reason: String?
        public var detail: String?
        public var version: String?
        public var host: Host?
        /// 清单标了必填、用户还没填的设置项的名字;有这一栏时引擎不调用脚本。加载了才有。
        public var needsSetup: [String]?
        /// 清单声明要一个文件夹时它此刻的状态:`ok`、`not_set`(还没选)、`unavailable`(引擎最近一次打不开)。加载了才有。
        public var folder: String?

        public static let folderUnavailable = "unavailable"

        public var isLoaded: Bool { state == "loaded" }

        /// 连着出错被引擎自动停用时是原因代码(`errors` / `memory`,引擎 pluginhealth.go),否则 nil。
        public var autoDisabledReason: String? {
            !isLoaded && reason == Self.autoDisabledCode ? (detail ?? "") : nil
        }

        public static let autoDisabledCode = "auto_disabled"

        public init(id: String, state: String, reason: String? = nil, detail: String? = nil, version: String? = nil, host: Host? = nil,
                    needsSetup: [String]? = nil, folder: String? = nil) {
            self.folder = folder
            self.id = id
            self.state = state
            self.reason = reason
            self.detail = detail
            self.version = version
            self.host = host
            self.needsSetup = needsSetup
        }
    }

    public struct Host: Codable, Equatable, Sendable {
        public var running: Bool
        public var loadError: String?
        public var lastEnd: End?
        /// 退避到什么时候(unix 秒),这之前不拉进程。
        public var retryAt: Int64?

        public init(running: Bool, loadError: String? = nil, lastEnd: End? = nil, retryAt: Int64? = nil) {
            self.running = running
            self.loadError = loadError
            self.lastEnd = lastEnd
            self.retryAt = retryAt
        }
    }

    public struct End: Codable, Equatable, Sendable {
        public var reason: String
        public var exitCode: Int
        public var at: Int64

        public init(reason: String, exitCode: Int, at: Int64) {
            self.reason = reason
            self.exitCode = exitCode
            self.at = at
        }
    }

    public init(updatedAt: Int64, pid: Int32, hostAvailable: Bool, plugins: [Entry]) {
        self.updatedAt = updatedAt
        self.pid = pid
        self.hostAvailable = hostAvailable
        self.plugins = plugins
    }

    public static func decode(_ data: Data) -> LyricPluginStatusFile? {
        try? JSONDecoder().decode(LyricPluginStatusFile.self, from: data)
    }

    public static var standardURL: URL { LyrimusePaths.configFile("lyrimuse-lyric-plugins-status.json") }

    public func entry(_ id: String) -> Entry? { plugins.first { $0.id == id } }

    /// 被引擎自动停用着的插件 id。
    public var autoDisabledIDs: Set<String> {
        Set(plugins.filter { $0.autoDisabledReason != nil }.map(\.id))
    }
}

/// 被引擎自动停用着的插件 id,给界面上每次重画都要问的地方读(搜索候选的「歌词源可用情况」)。读的时候距上次读状态文件
/// 超过 `maxAge` 秒才重读,别在视图的 body 里直接读文件。
public final class LyricPluginAutoDisabledTable: @unchecked Sendable {
    public static let shared = LyricPluginAutoDisabledTable {
        FileIO.read(LyricPluginStatusFile.standardURL).flatMap(LyricPluginStatusFile.decode)?.autoDisabledIDs ?? []
    }

    public static let maxAge: TimeInterval = 3

    private let lock = NSLock()
    private let loader: () -> Set<String>
    private var cached: Set<String> = []
    private var loadedAt: Date?

    public init(loader: @escaping () -> Set<String>) { self.loader = loader }

    public var ids: Set<String> {
        lock.lock(); defer { lock.unlock() }
        if let loadedAt, Date().timeIntervalSince(loadedAt) < Self.maxAge { return cached }
        cached = loader()
        loadedAt = Date()
        return cached
    }

    public func invalidate() {
        lock.lock(); defer { lock.unlock() }
        loadedAt = nil
    }
}

// MARK: - 设置页上的摘要、列表页卡顶的提示

/// 自定义歌词来源的一句摘要说哪一种,实验室那一行入口的行尾用它,见 14 章决策 261、274。
public enum LyricPluginsSummary: Equatable, Sendable {
    /// 一个都没装。
    case noneAdded
    /// 装着:开着且已加载的个数(全都停用着就是 0)、有问题的个数。
    case inUse(Int, problems: Int)

    public static func of(installed: Int, inUse: Int, problems: Int) -> LyricPluginsSummary {
        installed == 0 ? .noneAdded : .inUse(inUse, problems: problems)
    }
}

/// 列表页「来源」卡顶上的那一条提示。
public enum LyricPluginBanner: Equatable, Sendable {
    /// 缺脚本运行组件(状态文件 `hostAvailable` 为 false)。
    case hostUnavailable
    /// 有来源开着,引擎没在跑。
    case engineNotRunning

    /// 缺运行组件优先。`anyOn` 是设置里有没有开着的来源:一个都没开时引擎不写状态文件,它在不在都不说。
    public static func of(hostAvailable: Bool?, anyOn: Bool, engineRunning: Bool) -> LyricPluginBanner? {
        if hostAvailable == false { return .hostUnavailable }
        return anyOn && !engineRunning ? .engineNotRunning : nil
    }
}

// MARK: - plugin-validate 输出(引擎 pluginvalidatecli.go)

public struct LyricPluginIssue: Codable, Equatable, Sendable {
    public var stage: String
    public var code: String
    public var field: String?
    public var limit: String?
    public var detail: String?

    public init(stage: String, code: String, field: String? = nil, limit: String? = nil, detail: String? = nil) {
        self.stage = stage
        self.code = code
        self.field = field
        self.limit = limit
        self.detail = detail
    }
}

public struct LyricPluginManifest: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var version: String
    public var apiVersion: String?
    public var author: String?
    public var homepage: String?
    public var description: String?
    public var hosts: [String]
    public var hostRules: [HostRule]?
    public var provides: [String]
    public var rounds: String?
    public var requery: String?
    public var externalIds: [String]?
    /// 清单声明要接收的、别的歌词来源找到的曲目 ID 的键。
    public var peerIds: [String]?
    public var limits: [String: JSONValue]?
    public var raisedLimits: [String]?
    /// 清单里写的检查更新地址,没写时没有这一项。
    public var updateURL: String?
    /// 清单里写的 Ed25519 公钥(32 字节的标准 base64),没写时没有这一项。
    public var publicKey: String?
    /// 清单声明要用户填的设置项。
    public var settings: [LyricPluginSettingDecl]?
    /// 清单声明要一个文件夹时有这一项。
    public var folder: LyricPluginFolderDecl?

    public struct HostRule: Codable, Equatable, Sendable {
        public var scheme: String
        public var host: String
        public var port: Int?
        public var wildcard: Bool?
        public var `private`: Bool?
    }

    public init(id: String, name: String, version: String, hosts: [String], provides: [String],
                author: String? = nil, rounds: String? = "all", externalIds: [String]? = [], peerIds: [String]? = [],
                limits: [String: JSONValue]? = nil, raisedLimits: [String]? = [], settings: [LyricPluginSettingDecl]? = nil,
                folder: LyricPluginFolderDecl? = nil) {
        self.settings = settings
        self.folder = folder
        self.id = id
        self.name = name
        self.version = version
        self.hosts = hosts
        self.provides = provides
        self.author = author
        self.rounds = rounds
        self.externalIds = externalIds
        self.peerIds = peerIds
        self.limits = limits
        self.raisedLimits = raisedLimits
    }
}

public struct LyricPluginValidation: Codable, Equatable, Sendable {
    public var ok: Bool
    public var sha256: String?
    public var bytes: Int?
    public var manifest: LyricPluginManifest?
    public var errors: [LyricPluginIssue]
    public var warnings: [LyricPluginIssue]

    public init(ok: Bool, sha256: String?, bytes: Int?, manifest: LyricPluginManifest?, errors: [LyricPluginIssue] = [], warnings: [LyricPluginIssue] = []) {
        self.ok = ok
        self.sha256 = sha256
        self.bytes = bytes
        self.manifest = manifest
        self.errors = errors
        self.warnings = warnings
    }

    public static func decode(_ data: Data) -> LyricPluginValidation? {
        guard let v = try? JSONDecoder().decode(Lenient.self, from: data) else { return nil }
        return LyricPluginValidation(ok: v.ok ?? false, sha256: v.sha256, bytes: v.bytes, manifest: v.manifest,
                                     errors: v.errors ?? [], warnings: v.warnings ?? [])
    }

    private struct Lenient: Decodable {
        var ok: Bool?
        var sha256: String?
        var bytes: Int?
        var manifest: LyricPluginManifest?
        var errors: [LyricPluginIssue]?
        var warnings: [LyricPluginIssue]?
    }

    /// 宿主进程起不来这类「此刻在这台机器上验不了」的错:跟脚本本身写错分开显示。
    public var isHostProblem: Bool {
        errors.contains { $0.stage == "host" }
    }
}

// MARK: - meta.json(引擎 pluginstore.go parsePluginMeta)

/// App 安装时写的 meta.json。引擎只读 sha256 / hosts / limits / rounds / externalIds / peerIds / sourceURL / settings / folder
/// 九个键(大小写不敏感),其余是界面展示用的,不能跟这九个只差大小写;内容算进插件指纹,别放会频繁变的东西。
public struct LyricPluginMeta: Codable, Equatable, Sendable {
    public var sha256: String
    public var hosts: [String]
    public var limits: [String: JSONValue]?
    public var rounds: String?
    public var externalIds: [String]?
    /// 用户确认过的、别的歌词来源找到的曲目 ID 的键;引擎只把这几种交给脚本。
    public var peerIds: [String]?
    /// 用户确认时清单声明的设置项。引擎读各项的 `name` 和 `type`:清单里的凭据项不在这里面就不加载;界面照它画输入框。
    public var settings: [LyricPluginSettingDecl]?
    /// 用户确认时清单的 `folder`;清单没声明时没有这一项。清单要文件夹而这里没有,引擎不加载。
    public var folder: LyricPluginFolderDecl?
    /// 安装来源地址:粘贴地址装的记那个地址,本机文件装的是空串。
    public var sourceURL: String?
    /// 清单的 `updateURL`,检查更新先用它(`LyricPluginUpdate.address`);清单没写是空串。
    public var updateURL: String?
    /// 安装时验过签名的清单 `publicKey`(记下的公钥),清单没写是空串。之后的更新必须是同一把钥签的
    /// (`LyricPluginSigning.check`);引擎不读它。
    public var publicKey: String?
    public var name: String?
    public var version: String?
    public var author: String?
    public var provides: [String]?
    /// 清单比默认调高了的限额名(maxResponseBytes / maxRequestsPerCall / fetchTop)。
    public var raisedLimits: [String]?
    /// ISO 8601。
    public var installedAt: String?
    /// 用户把被自动停用的来源再打开的时刻(ISO 8601,带毫秒)。引擎不读它的值:meta.json 的内容变了,引擎就把这个来源
    /// 自动停用的记录丢掉、重新加载(引擎 pluginhealth.go 的 heldBack)。重装、更新时不带过去。
    public var resumedAt: String?

    public init(validation: LyricPluginValidation, installedAt: Date) {
        let m = validation.manifest
        sha256 = validation.sha256 ?? ""
        hosts = m?.hosts ?? []
        limits = m?.limits
        rounds = m?.rounds
        externalIds = m?.externalIds ?? []
        peerIds = m?.peerIds ?? []
        settings = m?.settings ?? []
        folder = m?.folder
        sourceURL = ""
        updateURL = m?.updateURL ?? ""
        publicKey = m?.publicKey ?? ""
        name = m?.name
        version = m?.version
        author = m?.author
        provides = m?.provides
        raisedLimits = m?.raisedLimits ?? []
        self.installedAt = Self.dateFormatter.string(from: installedAt)
    }

    public var installedDate: Date? { installedAt.flatMap { Self.dateFormatter.date(from: $0) } }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) -> LyricPluginMeta? {
        try? JSONDecoder().decode(LyricPluginMeta.self, from: data)
    }

    private static let dateFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

// MARK: - plugin-test 输出(引擎 plugintestcli.go)

public struct LyricPluginTestReport: Codable, Equatable, Sendable {
    public var ok: Bool?
    public var plugin: Plugin?
    public var outcome: Outcome?
    public var picked: Picked?
    public var lyrics: Lyrics?
    public var searches: [Search]?
    public var requests: [Request]?
    public var requestCount: Int?
    public var limitsHit: [String]?
    public var cooldown: Cooldown?
    public var elapsedMs: Int?
    public var logs: [String]?
    public var errors: [LyricPluginIssue]?

    public struct Cooldown: Codable, Equatable, Sendable {
        public var active: Bool?
        public var remainingMs: Int?
    }

    public struct Plugin: Codable, Equatable, Sendable {
        public var id: String?
        public var name: String?
        public var version: String?
    }

    public struct Outcome: Codable, Equatable, Sendable {
        public var status: String
        public var retryAfterSecs: Int?
    }

    public struct Item: Codable, Equatable, Sendable {
        public var accepted: Bool?
        /// 没过核对时卡在哪一道:title / artist / version / language / duration。
        public var reason: String?
    }

    public struct Picked: Codable, Equatable, Sendable {
        public var id: String?
        public var title: String?
        public var artist: String?
        public var album: String?
        public var durationSecs: Double?
    }

    public struct Lyrics: Codable, Equatable, Sendable {
        public var synced: Bool?
        public var word: Bool?
        public var plain: Bool?
        public var translation: Bool?
        public var instrumental: Bool?
        public var lines: Int?
        public var preview: [String]?
    }

    public struct Search: Codable, Equatable, Sendable {
        public var index: Int?
        public var itemCount: Int?
        public var accepted: Int?
        public var items: [Item]?
        public var error: StageError?
    }

    public struct StageError: Codable, Equatable, Sendable {
        public var status: String?
        public var detail: String?
    }

    public struct Request: Codable, Equatable, Sendable {
        public var method: String?
        public var url: String?
        public var status: Int?
        public var bytes: Int?
        public var elapsedMs: Int?
        public var error: RequestError?

        /// 请求列表行尾那一栏:没拿到应答或被挡下时是错误的 limit / reason / 错误码,否则是状态码。
        public var statusLabel: String {
            if let error { return error.limit ?? error.reason ?? error.code.map(String.init) ?? "" }
            return status.map(String.init) ?? ""
        }
    }

    /// 字段类型跟引擎 `pluginTestRequestError` 一致:code 是数字协议错误码,类型不符整份报告解码失败。
    public struct RequestError: Codable, Equatable, Sendable {
        public var code: Int?
        public var message: String?
        public var reason: String?
        public var limit: String?
        public var retryAfterMs: Int?
    }

    public static func decode(_ data: Data) -> LyricPluginTestReport? {
        try? JSONDecoder().decode(LyricPluginTestReport.self, from: data)
    }

    /// 结果归哪一类,决定测试结果卡的样子。
    public enum Kind: Equatable, Sendable {
        case found
        case notFound
        case limited
        case failed
    }

    /// 没过核对的条目按原因计数,按 title / artist / version / language / duration 的次序,其余原因排最后。
    public var rejectionCounts: [(reason: String, count: Int)] {
        var counts: [String: Int] = [:]
        for search in searches ?? [] {
            for item in search.items ?? [] where item.accepted == false {
                counts[item.reason ?? "", default: 0] += 1
            }
        }
        let order = ["title", "artist", "version", "language", "duration"]
        return counts.sorted {
            let a = order.firstIndex(of: $0.key) ?? order.count, b = order.firstIndex(of: $1.key) ?? order.count
            return a == b ? $0.key < $1.key : a < b
        }.map { ($0.key, $0.value) }
    }

    public var itemTotal: Int { (searches ?? []).reduce(0) { $0 + ($1.itemCount ?? 0) } }
    public var acceptedTotal: Int { (searches ?? []).reduce(0) { $0 + ($1.accepted ?? 0) } }

    public var kind: Kind {
        let status = outcome?.status ?? ""
        if status == "FOUND" || status == "INSTRUMENTAL" { return .found }
        if status == "RATE_LIMITED" || !(limitsHit ?? []).isEmpty { return .limited }
        if status == "NOT_FOUND" || status == "NO_LYRICS" || status == "SKIPPED" { return .notFound }
        return .failed
    }
}

// MARK: - 脱敏(诊断包、遥测)

public enum LyricPluginRedaction {
    /// 字面替换的最短长度:更短的名字多半也是普通词。
    static let minimumTokenLength = 4

    /// 模板是 NSRegularExpression 的替换模板(`$1` 是第一组)。引擎日志按 logfmt 写,msg 里的引号是 `\"`,两种写法都要认。
    private static let patterns: [(NSRegularExpression, String)] = [
        (#"plugin:[A-Za-z0-9._-]+"#, LyricPluginSource.anonymousName),
        (#"plugin directory (\\?)"[^"\\\n]*\\?""#, #"plugin directory $1"plugin$1""#),
        (#"plugins/[A-Za-z0-9._-]+"#, "plugins/plugin"),
        // 脚本自己打的日志(引擎 pluginhostapi.go 的 `lyrics: plugin <id> [<级别>] <正文>`):正文是脚本写的,可能带它的主机和网址,只留级别。
        (#"lyrics: plugin [^\s\[]+ \[([a-z]+)\](?:\\"|[^"\n])*"#, "lyrics: plugin plugin [$1]"),
        // 宿主 stderr 转进引擎日志的脚本异常(plugin-host runtime.go 的 settle):异常文本是脚本写的,同上只留类别。
        (#"(host stderr: uncaught exception outside the plugin's entry points)(?:\\"|[^"\n])*"#, "$1"),
    ].compactMap { pattern, template in
        (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
    }

    /// 插件 id、名字、主机、脚本地址一律抹掉:先按 `plugin:<id>` 这类写法整段换成 `plugin`(兜住已删插件留在旧日志里的),
    /// 再把已装插件的 id / 名字 / 主机按长度从长到短字面替换。
    public static func redact(_ text: String, tokens: [String]) -> String {
        var out = text
        for (regex, template) in patterns {
            let range = NSRange(out.startIndex..., in: out)
            out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: template)
        }
        let usable = Set(tokens.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= minimumTokenLength })
        for token in usable.sorted(by: { $0.count > $1.count }) {
            out = out.replacingOccurrences(of: token, with: LyricPluginSource.anonymousName)
        }
        return out
    }

    /// 一个已装插件要抹掉的字面串:id、名字、作者、安装来源地址和更新地址(整条、文件名、主机)、每个主机(去掉协议和
    /// 端口的主机名,和原样的地址)。回环主机不算:它指认不了插件,换掉会把别处日志里的本机地址一起改成 `plugin`。
    public static func tokens(id: String, meta: LyricPluginMeta?) -> [String] {
        var out = [id]
        if let meta {
            out += [meta.name, meta.author].compactMap { $0 }
            for address in [meta.sourceURL, meta.updateURL].compactMap({ $0 }) where !address.isEmpty {
                out.append(address)
                out.append(URL(string: address)?.lastPathComponent ?? (address as NSString).lastPathComponent)
                if let host = URL(string: address)?.host, !isLoopback(host) { out.append(host) }
            }
            for host in meta.hosts where !isLoopback(hostName(host)) {
                out.append(host)
                out.append(hostName(host))
            }
        }
        return out
    }

    static func isLoopback(_ name: String) -> Bool {
        let n = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return n == "localhost" || n.hasSuffix(".localhost") || n == "::1" || n == "0.0.0.0" || n.hasPrefix("127.")
    }

    /// `https://*.lyrics.example.com:8443` → `lyrics.example.com`。
    public static func hostName(_ rule: String) -> String {
        var s = rule
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        if s.hasPrefix("*.") { s.removeFirst(2) }
        if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
            s = String(s[...close])
        } else if let colon = s.lastIndex(of: ":") {
            s = String(s[..<colon])
        }
        return s
    }
}
