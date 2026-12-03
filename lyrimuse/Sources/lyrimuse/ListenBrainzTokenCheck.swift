import Foundation
import LyrimuseCore

// 拿 Token 反查用户名 —— 用户不用再手抄一遍自己的用户名。
//
// ListenBrainz 有个专门干这件事的接口:GET /1/validate-token,带上 Token 就会返回它属于谁。
// 原来「账户信息」里除了 Token 还有一个"用户名(听歌报告需要)"输入框,那是把服务端已经
// 知道的东西再让用户手打一遍 —— 打错了还只会在几天后的听歌报告里才暴露出来。
//
// 校验结果同时兼作这张卡的连接状态:填对了当场显示"已连接:某某",填错了当场说 Token 无效,
// 不用等到下一次真正提交播放记录时才知道。
@MainActor
final class ListenBrainzTokenCheck: ObservableObject {
    /// `unreachable` 跟「无效」必须分开:连不上不代表 Token 有问题,显示成无效会让人白白去重新生成一个。
    typealias State = ListenBrainzTokenState

    @Published private(set) var state: State = .empty

    private var task: Task<Void, Never>?
    private var lastChecked = ""
    /// `state` 是哪个 Token 的结论(去掉首尾空白)。每处都先写它、再写 `state`:订阅 `$state` 的一拍里读到的已经是这一次的。
    var checkedToken: String { lastChecked }
    /// 这个实例看到过非空 Token 没有(清空了也算看到过)。快速路径只给「页面刚打开、Token 还是存着的那个」用。
    private var hasSeenToken = false

    /// 连不上时自动重试的间隔(秒)。界面上「连不上」那句承诺了会自动重试。
    private static let retryDelays: [UInt64] = [30, 60, 120]

    /// Token 变化时调。自带防抖 —— 输入框每敲一个字符都会来一次,不防抖就是一串废请求。
    ///
    /// knownUser 传已经持久化下来的用户名(ConfigStore.listenbrainzUser)。有它的话**首次**
    /// 调用直接认,不转圈也不发请求 —— 这个对象是页面上的 @StateObject,离开设置页再回来
    /// 就是个新实例、state 退回 .empty,而 Token 一个字都没变。现象是的正是这个:
    /// "这个 yudaotor 没有持久化吗,为什么我刚才切进去看的时候还在转圈"。
    func tokenChanged(_ token: String, knownUser: String = "", onResolvedUser: @escaping (String) -> Void) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        task?.cancel()
        guard !trimmed.isEmpty else {
            lastChecked = ""
            state = .empty
            // 清空过就不再信存着的用户名:接着粘贴的是另一个 Token 时,它还是上一个 Token 的主人。
            hasSeenToken = true
            return
        }
        // 同一个 Token 已经查过就别再查(切换页面/重绘都会走到这里)。
        if trimmed == lastChecked, case .valid = state { return }

        // 新实例 + 手上已经有存好的用户名:先当它有效,页面立刻是"已连接:xxx"。
        //
        // 只在 lastChecked 为空(= 这个实例还没查过任何东西)时才走这条快速路径。用户在
        // 输入框里改 Token 时 lastChecked 早就被设成旧 Token 了,不会命中,照常走校验 ——
        // 否则改完 Token 会一直显示旧用户名。
        if !hasSeenToken, !knownUser.isEmpty {
            hasSeenToken = true
            lastChecked = trimmed
            state = .valid(user: knownUser)
            // 仍然在后台**静默**复核一次(不置 .checking、不转圈):Token 可能是从别处导进来的,
            // 跟存着的用户名对不上;真对不上时下面会把 state 纠正过来。
            task = Task { [weak self] in
                let outcome = await Self.validate(token: trimmed)
                guard !Task.isCancelled, let self else { return }
                // 静默复核没问到(断网、服务端限流):维持「已连接」,不把存好的状态改成连不上。
                if outcome != .valid(user: knownUser), outcome != .unreachable {
                    self.state = outcome
                    if case .valid(let user) = outcome { onResolvedUser(user) }
                }
            }
            return
        }

        hasSeenToken = true
        lastChecked = trimmed
        state = .checking
        task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            var outcome = await Self.validate(token: trimmed)
            // 连不上就隔一会儿再问,最多三次;期间界面显示「连不上」。Token 一改这个 Task 就被取消。
            for delay in Self.retryDelays where outcome == .unreachable {
                guard !Task.isCancelled else { return }
                self?.state = outcome
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                guard !Task.isCancelled else { return }
                outcome = await Self.validate(token: trimmed)
            }
            guard !Task.isCancelled else { return }
            self?.lastChecked = trimmed
            self?.state = outcome
            if case .valid(let user) = outcome { onResolvedUser(user) }
        }
    }

    /// 这个 Token 刚由另一个实例校验通过、要写进配置:当它已经查过,配置一变跟着调 `tokenChanged` 时不再转圈、不再发请求。
    func adopt(token: String, user: String) {
        task?.cancel()
        hasSeenToken = true
        lastChecked = token.trimmingCharacters(in: .whitespacesAndNewlines)
        state = .valid(user: user)
    }

    private static func validate(token: String) async -> State {
        guard let url = URL(string: "https://api.listenbrainz.org/1/validate-token") else {
            return .unreachable
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        let start = Date()
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            NetworkAuditLog.record(service: "listenbrainz", operation: "validate-token", host: url.host ?? "api.listenbrainz.org",
                                   statusCode: status, durationMs: Date().timeIntervalSince(start) * 1000, error: nil)
            // 实测(直接打这个接口核对过):Token 不对时服务端回的是
            // **HTTP 200 + {"valid":false}**,不是 401。所以真正的判据是下面那个 valid 字段,
            // 这一行只是兜底 —— 万一哪天它改成标准的鉴权失败,也别把 401 当成"网络没问到"。
            if status == 401 { return .invalid }
            // 限流、服务端出错:问不出 Token 对不对,不能说成「无效」(那会让人白白去重新生成一个)。
            if let status, status == 429 || status >= 500 { return .unreachable }
            guard
                let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return .unreachable }
            guard object["valid"] as? Bool == true else { return .invalid }
            // valid 为真却没给用户名,当成没问到 —— 别把空字符串写进配置。
            guard let user = object["user_name"] as? String, !user.isEmpty else {
                return .unreachable
            }
            return .valid(user: user)
        } catch {
            NetworkAuditLog.record(service: "listenbrainz", operation: "validate-token", host: url.host ?? "api.listenbrainz.org",
                                   statusCode: nil, durationMs: Date().timeIntervalSince(start) * 1000, error: error)
            return .unreachable
        }
    }
}

/// `debug/listenbrainz-link?state=…` 要 ListenBrainz 页当作的状态;nil = 照真的画。只在内存里,App 重启即撤。
@MainActor
final class ListenBrainzLinkPreviewStore: ObservableObject {
    static let shared = ListenBrainzLinkPreviewStore()

    @Published private(set) var state: ListenBrainzLinkPreview?
    /// 每来一次链接加一,同一个状态再发一次页面也重放。
    @Published private(set) var revision = 0

    /// `rejected` 造一次被拒(盖观察器的 `info`),nil 连它一起撤;别的状态不动它,`validated` 撤的就是先前造的那一次。
    func set(_ state: ListenBrainzLinkPreview?) {
        let watcher = ListenBrainzSubmitStatusWatcher.shared
        switch state {
        case .rejected:
            watcher.setDebugOverride(ListenBrainzSubmitStatus.Info(schema: ListenBrainzSubmitStatus.currentSchema, kind: "auth",
                                                                   status: 401, since: Int64(Date().timeIntervalSince1970)))
        case nil:
            watcher.setDebugOverride(nil)
        default:
            break
        }
        self.state = state
        revision += 1
    }
}
