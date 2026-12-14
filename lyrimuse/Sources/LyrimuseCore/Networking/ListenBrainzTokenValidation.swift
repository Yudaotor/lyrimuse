import CryptoKit
import Foundation

/// `GET /1/validate-token`:拿 Token 反查它属于谁。发往配置里的 `api_root`(跟引擎、统计同一个服务器)。见 12 章决策 185。
public enum ListenBrainzTokenValidation {
    /// 校验通过之后多久内不再静默复核(进程内,按服务器 + Token 的哈希记)。
    public static let recheckInterval: TimeInterval = 24 * 3600

    public static func url(root: String) -> URL? {
        URL(string: ListenBrainzReadAPI.root(root) + "/1/validate-token")
    }

    public static func request(root: String, token: String) -> URLRequest? {
        guard let url = url(root: root) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// 回包判成结论。Token 不对时服务端回 HTTP 200 + `{"valid":false}`,401 只是兜底;
    /// 限流、服务端出错、回包读不懂、valid 为真却没给用户名都算没问到(`unreachable`),不能说成「无效」。
    public static func outcome(status: Int, data: Data) -> ListenBrainzTokenState {
        if status == 401 { return .invalid }
        if status == 429 || status >= 500 { return .unreachable }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .unreachable }
        guard object["valid"] as? Bool == true else { return .invalid }
        guard let user = object["user_name"] as? String, !user.isEmpty else { return .unreachable }
        return .valid(user: user)
    }

    /// 校验通过过的 Token(只存哈希)→ 用户名和时刻。
    public struct Memo: Sendable {
        private var entries: [String: (user: String, at: Date)] = [:]

        public init() {}

        static func key(root: String, token: String) -> String {
            let digest = SHA256.hash(data: Data((ListenBrainzReadAPI.root(root) + "\n" + token).utf8))
            return digest.map { String(format: "%02x", $0) }.joined()
        }

        public mutating func remember(root: String, token: String, user: String, now: Date = Date()) {
            entries[Self.key(root: root, token: token)] = (user, now)
        }

        public mutating func forget(root: String, token: String) {
            entries[Self.key(root: root, token: token)] = nil
        }

        /// 这个 Token 在 `recheckInterval` 内校验出的就是 `user`。
        public func isFresh(root: String, token: String, user: String, now: Date = Date()) -> Bool {
            guard let e = entries[Self.key(root: root, token: token)] else { return false }
            return e.user == user && now.timeIntervalSince(e.at) < ListenBrainzTokenValidation.recheckInterval && e.at <= now
        }
    }
}
