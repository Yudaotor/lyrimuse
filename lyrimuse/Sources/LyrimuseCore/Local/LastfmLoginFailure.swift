import Foundation

/// 用 auth.getToken / auth.getSession 登录没成时,Last.fm 说的是哪种原因。只管向导里怎么说;key 算不算被拒仍归
/// `LastfmErrorClassifier`,这里归成 `keyInvalid` / `keySuspended` / `needsPro` 的正好是它的 `.keyRejected`。见 12 章决策 232。
public enum LastfmLoginFailure: Equatable, Sendable {
    /// 10:没有这把 key。
    case keyInvalid
    /// 26:key 被 Last.fm 停用。
    case keySuspended
    /// 33、message 提到 Pro、认不出的 403。
    case needsPro
    /// 13:签名不对,也就是 Secret 填错。
    case badSignature
    /// 14:浏览器里还没点允许。
    case notAuthorized
    /// 4、15:这次授权的 token 作废或过期。
    case tokenExpired
    /// 29。
    case rateLimited
    /// 8、11、16 和 HTTP 5xx。
    case server
    /// 应答里既没有码也没有 message。
    case unreadable
    /// 其余,带 Last.fm 的原话。
    case other(String)

    public var keyRejected: Bool {
        switch self {
        case .keyInvalid, .keySuspended, .needsPro: true
        default: false
        }
    }

    public static func classify(httpStatus: Int, body: Data) -> LastfmLoginFailure {
        let (cls, code, message) = LastfmErrorClassifier.classify(httpStatus: httpStatus, body: body)
        if cls == .keyRejected {
            let mentionsPro = message.range(of: LastfmErrorClassifier.proMessagePattern, options: .regularExpression) != nil
            switch code {
            case 10 where !mentionsPro: return .keyInvalid
            case 26 where !mentionsPro: return .keySuspended
            default: return .needsPro
            }
        }
        switch code {
        case 13: return .badSignature
        case 14: return .notAuthorized
        case 4, 15: return .tokenExpired
        case 29: return .rateLimited
        case 8, 11, 16: return .server
        default: break
        }
        if httpStatus >= 500 { return .server }
        return message.isEmpty ? .unreadable : .other(message)
    }
}
