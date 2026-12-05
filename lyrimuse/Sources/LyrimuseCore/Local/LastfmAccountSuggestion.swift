import Foundation
import LyrimuseCoreBase
import LyrimuseCoreLyrics

/// 「Last.fm 账号建议」里的一条:侧栏那一行的计数、建议页的每一行(仿系统设置「Apple 账户建议」)。纯值,单测见 LastfmTests。
public enum LastfmAccountSuggestion: Equatable, Sendable, Identifiable {
    /// 连接 Last.fm 那一趟没成功,带失败原因。
    case connectFailed(String)
    /// 授权失效(引擎熔断落了状态文件),Scrobble 已暂停。
    case authRevoked
    /// Last.fm 拒绝了 API Key(要求 key 的持有人订阅 Last.fm Pro),重新连接没用。
    case keyRejected
    /// 用户自己的 key 被拒、构建里的内置 key 能用:重新登录(内置 key 换 session)就能继续。
    case relogin
    /// 内置 key 被拒(作者还没开通 Pro):开通后自动恢复,或换用户自己的 key。
    case builtinKeyRejected
    /// Last.fm 跟 Spotify 的连接让 Spotify 重复记或漏记。
    case spotify(LastfmSpotifyLink.PlayersRowHint)

    public var id: String {
        switch self {
        case .connectFailed: return "connect-failed"
        case .authRevoked: return "auth-revoked"
        case .keyRejected: return "key-rejected"
        case .relogin: return "relogin"
        case .builtinKeyRejected: return "builtin-key-rejected"
        case .spotify: return "spotify"
        }
    }

    /// 此刻有哪些建议,要紧的在前。连接失败和授权失效都要重新连接,只出一条,连接失败优先;授权失效、key 被拒只在本地还有
    /// session key 时才算(断开之后留下的状态文件不算),key 被拒压过授权失效。跟账号状态 `destinationStatus` 的判定同一个顺序。
    /// key 被拒再细分:能改用内置 key 的(`ownKeyNeedsRelogin`)只要重新登录,被拒的是内置 key(`builtinKeyRejected`)另出一条。
    public static func current(connectFailure: String?, connected: Bool, authRevoked: Bool, keyRejected: Bool,
                               spotify: LastfmSpotifyLink.PlayersRowHint?,
                               ownKeyNeedsRelogin: Bool = false, builtinKeyRejected: Bool = false) -> [LastfmAccountSuggestion] {
        var out: [LastfmAccountSuggestion] = []
        if let connectFailure {
            out.append(.connectFailed(connectFailure))
        } else if connected, keyRejected, ownKeyNeedsRelogin {
            out.append(.relogin)
        } else if connected, keyRejected, builtinKeyRejected {
            out.append(.builtinKeyRejected)
        } else if connected, keyRejected {
            out.append(.keyRejected)
        } else if connected, authRevoked {
            out.append(.authRevoked)
        }
        if let spotify { out.append(.spotify(spotify)) }
        return out
    }
}
