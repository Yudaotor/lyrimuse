import Foundation
import LyrimuseCoreBase

// 自定义歌词来源的设置项:清单声明要用户填什么(引擎 pluginmanifest.go 的 settings),用户填的值写进插件目录里的
// `settings.json`(引擎 pluginsettings.go 读),其中凭据类的值存进钥匙串、文件里只记它填没填(引擎 pluginsecrets.go 读)。
// 清单声明要一个文件夹的,用户选的路径也记在 `settings.json` 里(引擎 pluginfolder.go 读)。见 14 章决策 271、273。

/// 清单 `settings` 里的一项。
public struct LyricPluginSettingDecl: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    /// `text` 或 `secret`。
    public var type: String
    public var label: String
    public var description: String?
    public var placeholder: String?
    public var required: Bool?

    public static let textType = "text"
    public static let secretType = "secret"
    /// 一个 text 项、一个凭据的值各最多多少字节(引擎 pluginSettingTextMaxBytes / pluginSecretMaxBytes)。
    public static let maxTextBytes = 1024
    public static let maxSecretBytes = 1024

    public init(name: String, type: String, label: String, description: String? = nil, placeholder: String? = nil, required: Bool? = nil) {
        self.name = name
        self.type = type
        self.label = label
        self.description = description
        self.placeholder = placeholder
        self.required = required
    }

    public var id: String { name }
    public var isSecret: Bool { type == Self.secretType }
    public var isRequired: Bool { required == true }

    /// 用户输入的一段内容存下来的样子:去掉首尾空白;空的、超过 `maxBytes` 字节的、带控制字符(含换行)的返回 nil。
    public static func cleaned(_ value: String, maxBytes: Int) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maxBytes,
              !trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        return trimmed
    }
}

/// 清单的 `folder`:这个来源要读用户选的一个文件夹里的歌词文件。
public struct LyricPluginFolderDecl: Codable, Equatable, Sendable {
    public var description: String?
    public var required: Bool?

    public init(description: String? = nil, required: Bool? = nil) {
        self.description = description
        self.required = required
    }

    public var isRequired: Bool { required == true }
}

/// 一个位置能不能当脚本读的文件夹,跟引擎同一条规则(pluginfolder.go 的 openPluginFolderRoot):得是读得到的文件夹,
/// 不能是文件系统的根、家目录或它上面的各级、Lyrimuse 的数据目录(连同它的上级和里面的位置)。引擎打开时照样再判一遍。
public enum LyricPluginFolderRule {
    public enum Problem: Equatable, Sendable {
        /// 不在了,或者不是文件夹。
        case notAFolder
        /// 是不许选的位置。
        case refused
    }

    /// `path` 是绝对路径;`home`、`dataDir` 是家目录和数据目录。能用返回 nil。
    public static func problem(path: String, home: String, dataDir: String) -> Problem? {
        guard path.hasPrefix("/") else { return .notAFolder }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return .notAFolder }
        let resolved = components(path)
        if resolved.count <= 1 || resolved == components(dataVolume) { return .refused }
        let homeParts = components(home), dataParts = components(dataDir)
        if homeParts.starts(with: resolved) { return .refused }
        if dataParts.starts(with: resolved) || resolved.starts(with: dataParts) { return .refused }
        return nil
    }

    /// 系统数据卷挂的位置。家目录这些在它下面还有一个路径(firmlink),解符号链接解不开,比位置前要换回短的那个;
    /// 它本身就是整个数据卷,跟根一样拒。引擎 pluginfolder.go 的 pluginFolderFirmlinked 是同一条。见 14 章决策 277。
    public static let dataVolume = "/System/Volumes/Data"

    /// 解开符号链接、换掉数据卷前缀之后的路径分段,第一段是 `/`。
    private static func components(_ path: String) -> [String] {
        func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
        return URL(fileURLWithPath: resolved(firmlinked(resolved(path)))).pathComponents
    }

    /// `path` 在数据卷下面、去掉卷前缀的那个路径是同一个文件夹时,换成后者;别的原样。
    static func firmlinked(_ path: String) -> String {
        guard path.hasPrefix(dataVolume + "/") else { return path }
        let short = String(path.dropFirst(dataVolume.count))
        var long = stat(), same = stat()
        guard stat(path, &long) == 0, stat(short, &same) == 0, long.st_dev == same.st_dev, long.st_ino == same.st_ino else { return path }
        return short
    }
}

/// `plugins/<id>/settings.json`:App 写,引擎读。`values` 是 text 项的值;`secrets` 记填过的凭据项,值是每次保存换一个的
/// 记号(引擎靠文件内容变了重读钥匙串),不是凭据本身;`folder` 是用户给这个来源选的文件夹的绝对路径。
public struct LyricPluginUserSettings: Codable, Equatable, Sendable {
    public var version: Int
    public var values: [String: String]
    public var secrets: [String: String]
    public var folder: String?

    public static let fileName = "settings.json"
    public static let currentVersion = 1

    public init(values: [String: String] = [:], secrets: [String: String] = [:], folder: String? = nil) {
        version = Self.currentVersion
        self.values = values
        self.secrets = secrets
        self.folder = folder
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        values = try container.decodeIfPresent([String: String].self, forKey: .values) ?? [:]
        secrets = try container.decodeIfPresent([String: String].self, forKey: .secrets) ?? [:]
        folder = (try? container.decodeIfPresent(String.self, forKey: .folder)).flatMap { $0 }.flatMap { $0.isEmpty ? nil : $0 }
    }

    public var isEmpty: Bool { values.isEmpty && secrets.isEmpty && folder == nil }

    /// 这一项用户填没填。text 项按引擎的口径:去掉首尾空白后非空、不超长、没有控制字符。
    public func isFilled(_ decl: LyricPluginSettingDecl) -> Bool {
        if decl.isSecret { return !(secrets[decl.name] ?? "").isEmpty }
        return LyricPluginSettingDecl.cleaned(values[decl.name] ?? "", maxBytes: LyricPluginSettingDecl.maxTextBytes) != nil
    }

    /// 标了必填、还没填的那几项的名字,按声明的先后。有这样的项时引擎不调用脚本。
    public func missing(_ decls: [LyricPluginSettingDecl]) -> [String] {
        decls.filter { $0.isRequired && !isFilled($0) }.map(\.name)
    }

    /// 只留 `decls` 里声明着的项;返回去掉的凭据项的名字。`keepFolder` 为假(清单不再要文件夹)时选的文件夹一起去掉。
    public mutating func prune(keeping decls: [LyricPluginSettingDecl], keepFolder: Bool = true) -> [String] {
        if !keepFolder { folder = nil }
        let texts = Set(decls.filter { !$0.isSecret }.map(\.name))
        let kept = Set(decls.filter(\.isSecret).map(\.name))
        values = values.filter { texts.contains($0.key) }
        let dropped = secrets.keys.filter { !kept.contains($0) }.sorted()
        secrets = secrets.filter { kept.contains($0.key) }
        return dropped
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// 读不懂、不是这一版的格式返回 nil。
    public static func decode(_ data: Data) -> LyricPluginUserSettings? {
        guard let settings = try? JSONDecoder().decode(LyricPluginUserSettings.self, from: data),
              settings.version == currentVersion else { return nil }
        return settings
    }
}

extension LyricPluginDirectory {
    private func settingsFile(_ id: String) -> URL { directory(id).appendingPathComponent(LyricPluginUserSettings.fileName) }

    /// 这个来源用户填的设置;没有文件、读不懂时是空的。
    public func userSettings(_ id: String) -> LyricPluginUserSettings {
        guard LyricPluginSource.isValidID(id), FileManager.default.fileExists(atPath: settingsFile(id).path) else { return LyricPluginUserSettings() }
        return FileIO.read(settingsFile(id)).flatMap(LyricPluginUserSettings.decode) ?? LyricPluginUserSettings()
    }

    /// 读改写 `settings.json`(原子写)。来源没装着时什么都不做,返回 false;内容没变不写。改完是空的就删掉文件。
    @discardableResult
    public func updateUserSettings(_ id: String, _ mutate: (inout LyricPluginUserSettings) -> Void) -> Bool {
        let fm = FileManager.default
        guard LyricPluginSource.isValidID(id), fm.fileExists(atPath: directory(id).appendingPathComponent(Self.scriptName).path) else { return false }
        let before = userSettings(id)
        var after = before
        mutate(&after)
        guard after != before else { return true }
        if after.isEmpty {
            return FileIO.remove(settingsFile(id))
        }
        guard let data = try? after.encoded() else { return false }
        return FileIO.write(data, to: settingsFile(id))
    }
}

/// 自定义歌词来源的凭据在钥匙串里的存取:一个来源一个条目,服务名带插件 id,账号跟凭据保险箱同一条规则,内容是一份
/// JSON(名字 → 值)的 base64。跟保险箱一样经 `/usr/bin/security` 读写(`KeychainCLI`),引擎读它不弹授权框。
/// App 写,引擎只读(pluginsecrets.go)。
public struct LyricPluginSecretStore: Sendable {
    public var account: String
    /// 为 nil 时用默认搜索列表(登录钥匙串);测试指到临时钥匙串文件。
    public var keychain: String?
    public var lockCheck: (@Sendable () -> Bool)?

    public init(account: String, keychain: String? = nil, lockCheck: (@Sendable () -> Bool)? = nil) {
        self.account = account
        self.keychain = keychain
        self.lockCheck = lockCheck
    }

    public static var standard: LyricPluginSecretStore {
        let dataDir = LyrimusePaths.configDir
        return LyricPluginSecretStore(
            account: StorageLayout.credentialAccount(dataDir: dataDir, roots: LyrimusePaths.storageRoots),
            lockCheck: { KeychainLock.check(hintIn: dataDir) })
    }

    public static func service(id: String) -> String { LyrimuseIdentity.bundleIdentifier + ".lyric-plugin." + id }

    /// 一个来源的凭据整份存在一个钥匙串条目里,改一个凭据是「读整份、改、写回整份」。两处同时改(面板里存、移除时清理)
    /// 不串行就会互相盖掉对方那一笔。全进程一把锁,只包住改动,读不用。见 14 章决策 282。
    private static let editLock = NSLock()

    private func cli(_ id: String) -> KeychainCLI {
        var cli = KeychainCLI(service: Self.service(id: id), account: account, keychain: keychain)
        cli.lockCheck = lockCheck
        return cli
    }

    /// 这个来源存着的全部凭据(名字 → 值);没有条目是空的。读不出、内容坏了抛错。
    public func values(_ id: String) throws -> [String: String] {
        guard let text = try cli(id).read(), !text.isEmpty else { return [:] }
        guard let data = Data(base64Encoded: text), let values = try? JSONDecoder().decode([String: String].self, from: data) else {
            throw KeychainCLI.Failure.unreadable
        }
        return values
    }

    /// 存一个凭据(有就覆盖)。`value` 要是 `LyricPluginSettingDecl.cleaned` 过的。原条目读不出时抛错、不覆盖;内容坏了的
    /// 条目整条换掉。
    public func set(_ id: String, name: String, value: String) throws {
        try Self.editLock.withLock {
            var all = (try? values(id)) ?? [:]
            if all.isEmpty { _ = try cli(id).read() }
            all[name] = value
            try write(id, all)
        }
    }

    /// 删掉一个凭据;最后一个删掉时条目一起删。
    public func clear(_ id: String, name: String) throws {
        try Self.editLock.withLock {
            var all = try values(id)
            guard all.removeValue(forKey: name) != nil else { return }
            try write(id, all)
        }
    }

    /// 只留 `names` 里的凭据。
    public func prune(_ id: String, keeping names: Set<String>) throws {
        try Self.editLock.withLock {
            let all = try values(id)
            let kept = all.filter { names.contains($0.key) }
            if kept.count != all.count { try write(id, kept) }
        }
    }

    /// 整个条目删掉(移除来源时);本来就没有也算成功。
    public func removeAll(_ id: String) throws {
        try Self.editLock.withLock { try cli(id).delete() }
    }

    private func write(_ id: String, _ values: [String: String]) throws {
        guard !values.isEmpty else {
            try cli(id).delete()
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try cli(id).write(try encoder.encode(values).base64EncodedString())
    }
}
