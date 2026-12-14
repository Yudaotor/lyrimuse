import Foundation
import LyrimuseCoreBase

/// 一个 ListenBrainz Token 的校验结论(`GET /1/validate-token`,App 侧 `ListenBrainzTokenCheck` 发)。
public enum ListenBrainzTokenState: Equatable, Sendable {
    case empty
    case checking
    case valid(user: String)
    case invalid
    /// 网络层面没问到(断网、超时、限流、服务端出错)。跟「无效」分开:不代表 Token 有问题。
    case unreachable
}

/// ListenBrainz 页「账号 Token」那一行的草稿。输入框只改草稿;草稿校验通过才交出一份 `Commit` 写进配置,
/// 校验不过、连不上的不交,配置里原来那个 Token 照用。见 12 章决策 113。
public struct ListenBrainzTokenEdit: Equatable, Sendable {
    /// 输入框里的内容。
    public var draft = ""
    /// 已有 Token 时点了「更改」、还没校验通过或取消。
    public private(set) var changing = false

    public init() {}

    /// 要写进配置的那一份:`token` 为空 = 断开。`clearsRejection`:换了一把 Token(或断开),上一把被拒的红标和通知该撤。
    public struct Commit: Equatable, Sendable {
        public let token: String
        public let user: String
        public let clearsRejection: Bool

        public init(token: String, user: String, clearsRejection: Bool) {
            self.token = token
            self.user = user
            self.clearsRejection = clearsRejection
        }

        /// 写进配置后「提交收听到 ListenBrainz」该拨成什么:原来没有 Token、这次存进一把(连上)打开,断开关上,
        /// 已有 Token 时换一把不动(nil)。同 Last.fm 连接成功打开「Scrobble 到 Last.fm」、断开关上。见 12 章决策 181。
        public func submitSwitch(savedToken: String) -> Bool? {
            if token.isEmpty { return false }
            return ListenBrainzTokenEdit.trimmed(savedToken).isEmpty ? true : nil
        }
    }

    /// 输入框展开着:还没有 Token,或点了「更改」。
    public func fieldOpen(savedToken: String) -> Bool {
        changing || Self.trimmed(savedToken).isEmpty
    }

    /// 「更改」:输入框预填已存的那把(界面上全选着,粘贴整个换掉)。草稿等于已存的那把时不校验、不提交(`draftUnchanged`)。
    /// 见 12 章决策 166。
    public mutating func beginChange(savedToken: String) {
        changing = true
        draft = Self.trimmed(savedToken)
    }

    /// 草稿跟已存的那把一样(去掉首尾空白后):等于没改。
    public func draftUnchanged(savedToken: String) -> Bool {
        let saved = Self.trimmed(savedToken)
        return !saved.isEmpty && Self.trimmed(draft) == saved
    }

    /// 改着已存的 Token 时,草稿是在已存那把的某处插进了一整把 Token(全选被点掉、光标落在框里再粘贴拼成的):
    /// 只留插进去的那把。插进去的不像一把完整 Token(`looksLikeToken`)就不动。返回改没改。
    @discardableResult
    public mutating func dropSplicedSavedToken(savedToken: String) -> Bool {
        let saved = Array(Self.trimmed(savedToken))
        let text = Array(draft)
        guard changing, !saved.isEmpty, text.count > saved.count else { return false }
        let inserted = text.count - saved.count
        for split in 0...saved.count {
            guard text[..<split].elementsEqual(saved[..<split]),
                  text[(split + inserted)...].elementsEqual(saved[split...]) else { continue }
            let pasted = Self.trimmed(String(text[split..<(split + inserted)]))
            guard Self.looksLikeToken(pasted) else { continue }
            draft = pasted
            return true
        }
        return false
    }

    /// ListenBrainz 的用户 Token 是一个 UUID(36 个字符、带连字符的那种写法)。
    public static func looksLikeToken(_ text: String) -> Bool {
        let value = trimmed(text)
        return value.count == 36 && UUID(uuidString: value) != nil
    }

    /// 「取消」:收起,配置里的 Token 不动。
    public mutating func cancel() {
        changing = false
        draft = ""
    }

    /// 「粘贴」:整个换掉草稿,去掉首尾空白;剪贴板里没有文字就不动。
    public mutating func paste(_ text: String?) {
        let value = Self.trimmed(text ?? "")
        guard !value.isEmpty else { return }
        draft = value
    }

    /// 草稿的校验结论到了:有效、且校验的正是此刻的草稿(`checkedToken`)才交出要写的那一份并收起输入框;无效、连不上、
    /// 还在查、结论属于改掉之前的草稿都不交,草稿留着。
    public mutating func resolve(_ state: ListenBrainzTokenState, checkedToken: String, savedToken: String) -> Commit? {
        guard case .valid(let user) = state, !user.isEmpty else { return nil }
        let token = Self.trimmed(draft)
        guard !token.isEmpty, Self.trimmed(checkedToken) == token else { return nil }
        changing = false
        draft = ""
        return Commit(token: token, user: user, clearsRejection: token != Self.trimmed(savedToken))
    }

    /// 「断开」:清掉 Token 和用户名。
    public mutating func disconnect() -> Commit {
        changing = false
        draft = ""
        return Commit(token: "", user: "", clearsRejection: true)
    }

    private static func trimmed(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum ListenBrainzLinks {
    /// 取 Token 的设置页(没登录会先去登录页)。
    public static let tokenPage = URL(string: "https://listenbrainz.org/settings/")!

    /// 管理连接的音乐服务(Spotify、Last.fm 导入等)的设置页。
    public static let musicServicesPage = URL(string: "https://listenbrainz.org/settings/music-services/details/")!

    /// 这个用户在 ListenBrainz 上的主页;用户名为空时为 nil。
    public static func profileURL(user: String) -> URL? {
        let name = user.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              let escaped = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/")))
        else { return nil }
        return URL(string: "https://listenbrainz.org/user/\(escaped)/")
    }
}

/// `debug/listenbrainz-link?state=…`:ListenBrainz 页当作这种状态来画,不写配置和钥匙串、不发校验请求、不写引擎状态文件。
public enum ListenBrainzLinkPreview: String, CaseIterable, Equatable, Sendable {
    /// 没连接:输入框展开、空着。
    case disconnected
    /// 没连接,粘贴了一个 Token、正在校验。
    case checking
    /// 点了「更改」、粘贴的 Token 校验判无效(没存,原来那个照用)。
    case invalid
    /// 点了「更改」、校验连不上 ListenBrainz。
    case unreachable
    /// 引擎报 Token 被拒(只盖观察器内存里那份,不弹通知)。
    case rejected
    /// 点了「更改」、粘贴的 Token 校验通过:走一遍真的收尾(撤红标、收起输入框),只是不写配置。
    case validated
    /// 连着账号、已存的 Token 这一次校验判了无效(没点「更改」)。
    case savedInvalid = "saved-invalid"
    /// 连着账号、已存的 Token 这一次校验连不上 ListenBrainz(没点「更改」)。
    case savedUnreachable = "saved-unreachable"
    /// 连着账号、点了「更改 Token…」:输入框预填已存的那把、拿焦点并全选。草稿变了也不发校验请求。
    case change

    /// 页面当作还没连接。
    public var hidesConnection: Bool { self == .disconnected || self == .checking }

    /// 草稿那一格当作这个校验结论;nil = 不盖。
    public var draftState: ListenBrainzTokenState? {
        switch self {
        case .checking: return .checking
        case .invalid: return .invalid
        case .unreachable: return .unreachable
        case .disconnected, .rejected, .validated, .savedInvalid, .savedUnreachable, .change: return nil
        }
    }

    /// 已存那个 Token 当作这个校验结论;nil = 不盖。
    public var savedState: ListenBrainzTokenState? {
        switch self {
        case .savedInvalid: return .invalid
        case .savedUnreachable: return .unreachable
        default: return nil
        }
    }

    /// 草稿里放什么(只为输入框里有几个圆点);nil = 空着。
    public var draftPlaceholder: String? {
        draftState == nil && self != .validated ? nil : "00000000-0000-0000-0000-000000000000"
    }
}
