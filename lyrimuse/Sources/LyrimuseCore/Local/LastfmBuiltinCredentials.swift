import CryptoKit
import Foundation

/// 发版构建放进 .app 的内置 Last.fm API key(`Contents/Resources/lastfm-app.dat`,lyrimuse/scripts/lastfm-app-blob.py 写)。
/// 文件是轻度混淆、不是加密:base64 的「v1\n<key>\n<secret>」异或一段 SHA-256 密钥流。三处解码要一致:
/// 这里、引擎 lastfmbuiltin.go、生成脚本(两边单测解同一个向量)。见 12 章决策 104。
public enum LastfmBuiltinCredentials {
    public static let resourceName = "lastfm-app"
    public static let resourceExtension = "dat"
    static let maskSeed = "me.yudaotor.lyrimuse/lastfm-app"

    public struct Pair: Equatable, Sendable {
        public let key: String
        public let secret: String
        public init(key: String, secret: String) {
            self.key = key
            self.secret = secret
        }
    }

    static func mask(_ count: Int) -> [UInt8] {
        var out: [UInt8] = []
        var i = 0
        while out.count < count {
            out.append(contentsOf: SHA256.hash(data: Data("\(maskSeed):\(i)".utf8)))
            i += 1
        }
        return Array(out.prefix(count))
    }

    /// 解不出来(格式不对、被截断、没混淆的明文)返回 nil。
    public static func decode(_ data: Data) -> Pair? {
        guard let text = String(data: data, encoding: .utf8),
              let decoded = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        var raw = [UInt8](decoded)
        let m = mask(raw.count)
        for i in raw.indices { raw[i] ^= m[i] }
        guard let plain = String(bytes: raw, encoding: .utf8) else { return nil }
        let parts = plain.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == "v1", !parts[1].isEmpty, !parts[2].isEmpty,
              !(parts[1] + parts[2]).contains(where: \.isWhitespace) else { return nil }
        return Pair(key: parts[1], secret: parts[2])
    }

    /// 单测造文件用,跟生成脚本的 encode 同一个算法。
    public static func encode(key: String, secret: String) -> String {
        var plain = [UInt8]("v1\n\(key)\n\(secret)".utf8)
        let m = mask(plain.count)
        for i in plain.indices { plain[i] ^= m[i] }
        return Data(plain).base64EncodedString()
    }
}

/// lyrimuse-lastfm-keys.json(引擎写,lastfmkeystate.go)里一把 key 的结论,键是 `own` / `builtin`。
public struct LastfmKeyHealth: Decodable, Equatable, Sendable {
    public let state: String
    public let at: Int64
    public let checked: Int64
    public var error: Int?
    public var status: Int?
    /// key 的 SHA-256 前 8 位十六进制;跟现在这把对不上的结论不认。
    public var fp: String?

    public init(state: String, at: Int64, checked: Int64, error: Int? = nil, status: Int? = nil, fp: String? = nil) {
        self.state = state
        self.at = at
        self.checked = checked
        self.error = error
        self.status = status
        self.fp = fp
    }

    public var rejected: Bool { state == "rejected" }
}

/// 只读请求用哪把 key,跟引擎 lastfmReadKey 同一条规则:用户自己的 key 优先;它被拒之后 `recheck` 之内改用内置的,
/// 内置的也在被拒就仍用自己的。写入不走这里:session 只能配换它的那把 key 签名。
public enum LastfmKeyPolicy {
    public static let ownRole = "own"
    public static let builtinRole = "builtin"
    /// 同引擎 lastfmKeyRecheck。
    public static let recheck: TimeInterval = 3600

    public static func fingerprint(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// 这把 key 最近被拒过、还没到再试它的时候。
    public static func benched(_ key: String, role: String, health: [String: LastfmKeyHealth], now: Date) -> Bool {
        guard !key.isEmpty, let h = health[role], h.fp == fingerprint(key), h.rejected else { return false }
        return now.timeIntervalSince1970 - TimeInterval(h.checked) < recheck
    }

    public static func readKey(own: String, builtin: String?, health: [String: LastfmKeyHealth], now: Date) -> String {
        guard let builtin, !builtin.isEmpty else { return own }
        if own.isEmpty || own == builtin { return builtin }
        if benched(own, role: ownRole, health: health, now: now),
           !benched(builtin, role: builtinRole, health: health, now: now) {
            return builtin
        }
        return own
    }
}
