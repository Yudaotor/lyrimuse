import AppKit
import Combine
import Foundation
import LyrimuseCore
import os

private let logger = Logger(subsystem: "me.yudaotor.lyrimuse", category: "listenbrainz-love")

/// 在 ListenBrainz 上喜欢(recording feedback):正在放的这一首(歌词窗口「⋯」、灵动岛键、网页歌词,经 `ListeningLoveCoordinator`)
/// 和 ListenBrainz 页最近记录每一行的心。不露「讨厌」。
///
/// - **打在哪个录音上**(`ListenBrainzFeedback.resolveCurrent`):引擎回执里的录音 MBID(18 章决策 15 那条窄路径)→ 回执里的 msid →
///   点的时候自己发一条带 `return_msid` 的 playing_now 拿 msid(Pano Scrobbler 的做法)。测试曲、测试期开关开着时不发这一条。
///   最近记录的行用行自己的号(服务端映射的 MBID 优先,没有用 msid)。
/// - **读**:只在有展示面挂着时(`retain` / `release`)、换一首读一次;没有号的不读,状态当未知(照常可点)。
/// - **写**:乐观更新,写失败翻回、响一声,`failed` 一直亮到下一次点或换歌。撤销打在读到的喜欢着的那几个号上。连点按点击顺序串行落地,
///   读 / 写带代次,换歌后晚到的结果丢掉。
/// - 令牌、用户名、地址都取 `ListenBrainzStatsService.endpoint`(本机假服务器时一起换);请求经同一个限速闸、记请求审计。
/// 见 12 章决策 127。
@MainActor
final class ListenBrainzLoveModel: ObservableObject {
    static let shared = ListenBrainzLoveModel()

    struct Target: Equatable {
        let artist: String
        let title: String
        let album: String
    }

    /// 此刻点喜欢会打到的那一首;nil = 没连 ListenBrainz(没令牌)、没在放歌,或者在放有声内容(也就不会为它发 playing_now 拿号,
    /// 见 12 章决策 213)。
    @Published private(set) var target: Target?
    /// 已喜欢;nil = 还不知道(没号可问、读失败)。
    @Published private(set) var loved: Bool?
    /// 上一次写没成。
    @Published private(set) var failed = false
    /// 这一首用的号是从哪来的(`debug/state` 报)。
    @Published private(set) var refSource: ListenBrainzFeedback.RefSource?
    /// 最近记录各行的喜欢状态(按号);没读过的不在里面。
    @Published private(set) var rowLoved: [ListenBrainzFeedback.RecordingRef: Bool] = [:]
    /// 各行状态读回来的时刻;过了 `ListenBrainzFeedback.rowTTL` 重读。
    private var rowReadAt: [ListenBrainzFeedback.RecordingRef: Date] = [:]
    /// 本机点过的行和时刻;`ListenBrainzFeedback.rowOverrideWindow` 之内读回来的不盖。
    private var rowTouchedAt: [ListenBrainzFeedback.RecordingRef: Date] = [:]
    /// 正在读的号,同一个号不并发读两次。
    private var rowsLoading: Set<ListenBrainzFeedback.RecordingRef> = []
    /// `debug/listenbrainz-love` 盖着的状态;nil = 照真的。
    @Published private(set) var debugPreview: ListenBrainzLovePreview?

    private var ref: ListenBrainzFeedback.RecordingRef?
    private var lovedRefs: Set<ListenBrainzFeedback.RecordingRef> = []
    private var consumers = 0
    private var loadedTarget: Target?
    private var generation = 0
    private var writeChain: Task<Void, Never>?
    /// 排着、正在发的写有几次;不为 0 时不读(`loadIfNeeded`)。
    private var pendingWrites = 0
    private var rowWriteChain: Task<Void, Never>?
    private var rowsUser: String?
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        let pc = PlaybackCoordinator.shared
        pc.$title.map { _ in () }
            .merge(with: pc.$artist.map { _ in () },
                   pc.$album.map { _ in () },
                   ListeningStatsHub.shared.$nowPlayingIsSpoken.map { _ in () },
                   ListenBrainzStatsService.shared.$debugServer.map { _ in () },
                   ConfigStore.shared.objectWillChange.map { _ in () },
                   ListenBrainzSubmitStatusWatcher.shared.$receipts.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.recompute() }
            .store(in: &cancellables)
    }

    private var stats: ListenBrainzStatsService { .shared }

    /// 写得了:连着(有用户名)且有令牌。
    var canWrite: Bool { stats.endpoint.map { !$0.token.isEmpty } ?? false }

    func retain() {
        consumers += 1
        loadIfNeeded()
    }

    func release() {
        consumers = max(0, consumers - 1)
    }

    private func recompute() {
        let pc = PlaybackCoordinator.shared
        let next: Target? = canWrite && !pc.title.isEmpty && !pc.artist.isEmpty && !ListeningStatsHub.shared.nowPlayingIsSpoken
            ? Target(artist: pc.artist, title: pc.title, album: pc.album) : nil
        let receipt = ListenBrainzSubmitStatusWatcher.shared.receipts?.nowPlaying
        if next != target {
            target = next
            loved = nil
            failed = false
            ref = nil
            refSource = nil
            lovedRefs = []
            loadedTarget = nil
            generation &+= 1
        }
        // 号跟着回执走(回执晚到、引擎重发了另一份):自己发 playing_now 拿到的号不动。
        if let t = target, refSource != .playingNow {
            var next: (ListenBrainzFeedback.RecordingRef, ListenBrainzFeedback.RefSource)?
            if case .ref(let r, let source)? = ListenBrainzFeedback.resolveCurrent(receipt: receipt, artist: t.artist, title: t.title) {
                next = (r, source)
            }
            if next?.0 != ref {
                ref = next?.0
                refSource = next?.1
                lovedRefs = []
                loadedTarget = nil
                loadIfNeeded()
            }
        }
        let user = stats.endpoint?.user.lowercased()
        if user != rowsUser {
            rowsUser = user
            rowLoved = [:]
            rowReadAt = [:]
            rowTouchedAt = [:]
            rowsLoading = []
        }
    }

    private func loadIfNeeded() {
        guard consumers > 0, debugPreview == nil, let target, loadedTarget != target, let ep = stats.endpoint else { return }
        // 有写还没落地时不读:读不知道那次写,读回来的旧状态会盖掉点击后乐观显示的那一个,读时加的代次还会压掉写失败时的回滚。
        // 写全落地之后(toggle 收尾)再补读。
        guard pendingWrites == 0 else { return }
        loadedTarget = target
        var refs: [ListenBrainzFeedback.RecordingRef] = []
        if let ref { refs.append(ref) }
        if let receipt = ListenBrainzSubmitStatusWatcher.shared.receipts?.nowPlaying,
           ListenBrainzFeedback.receiptMatches(receipt, artist: target.artist, title: target.title) {
            if let m = receipt.recordingMBID, !m.isEmpty { refs.append(.mbid(m)) }
            if let m = receipt.recordingMSID, !m.isEmpty { refs.append(.msid(m)) }
        }
        guard !refs.isEmpty else {
            loadedTarget = nil
            return
        }
        generation &+= 1
        let gen = generation
        let limiter = stats.limiter
        Task { [weak self] in
            let scores = await ListenBrainzStatsService.fetch(ListenBrainzFeedback.readURL(root: ep.root, user: ep.user, refs: refs),
                                                              operation: "feedback-read", limiter: limiter,
                                                              parse: { ListenBrainzFeedback.parseScores($0) })
            guard let self, self.generation == gen, self.target == target else { return }
            guard case .success(let s) = scores else {
                self.loadedTarget = nil
                return
            }
            self.lovedRefs = ListenBrainzFeedback.lovedRefs(s, among: refs)
            self.loved = !self.lovedRefs.isEmpty
        }
    }

    /// 翻转当前这一首。
    func toggle() {
        if let preview = debugPreview {
            debugPreview = preview == .loved ? .unloved : .loved
            loved = debugPreview == .loved
            failed = false
            return
        }
        guard let target, let ep = stats.endpoint, !ep.token.isEmpty else { return }
        let newValue = !(loved ?? false)
        loved = newValue
        failed = false
        loadedTarget = target
        generation &+= 1
        let gen = generation
        let known = ref
        let knownLoved = lovedRefs
        let allowed = stats.allowsWrites(to: ep)
        let previous = writeChain
        let limiter = stats.limiter
        pendingWrites += 1
        writeChain = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer {
                self.pendingWrites -= 1
                if self.pendingWrites == 0 { self.loadIfNeeded() }
            }
            var ok = false
            var usedRef = known
            if allowed {
                if usedRef == nil {
                    usedRef = await self.fetchMSIDViaPlayingNow(target, endpoint: ep, limiter: limiter)
                    if let r = usedRef, self.target == target, self.ref == nil {
                        self.ref = r
                        self.refSource = .playingNow
                    }
                }
                if let r = usedRef {
                    let refs = newValue ? [r] : ListenBrainzFeedback.unloveRefs(write: r, lovedRefs: knownLoved)
                    ok = true
                    for each in refs where ok {
                        ok = await Self.write(each, loved: newValue, endpoint: ep, limiter: limiter)
                    }
                    if ok {
                        // 写排在队里时可能已经换了歌:lovedRefs 是此刻这一首的,别把上一首的号记进去
                        // (撤销时按集合全撤,会连带撤掉上一首的喜欢)。
                        if self.target == target {
                            if newValue { self.lovedRefs.insert(r) } else { self.lovedRefs = [] }
                        }
                        for each in refs { self.setRow(each, newValue) }
                    }
                }
            } else {
                logger.notice("listenbrainz: love write held for the real account")
            }
            guard !ok, self.generation == gen, self.target == target else { return }
            self.loved = !newValue
            self.failed = true
            ListeningFailureBeep.play()
        }
    }

    /// 点喜欢时还没有号:发一条只带歌手、歌名、专辑的 playing_now,拿回执里的 msid。测试曲、测试期开关开着时不发。
    private func fetchMSIDViaPlayingNow(_ target: Target, endpoint ep: ListenBrainzEndpoint,
                                        limiter: ListenBrainzRateLimiter) async -> ListenBrainzFeedback.RecordingRef? {
        guard !(await Self.testPlaybackHeld(artist: target.artist, title: target.title)) else {
            logger.notice("listenbrainz: love skipped playing_now for a test track")
            return nil
        }
        guard let url = ListenBrainzFeedback.playingNowURL(root: ep.root) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("Token " + ep.token, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = ListenBrainzFeedback.playingNowBody(artist: target.artist, title: target.title, album: target.album)
        guard case .success(let r) = await ListenBrainzStatsService.send(req, operation: "submit-playing-now-msid", limiter: limiter),
              (200..<300).contains(r.status), let msid = ListenBrainzFeedback.parseSubmitReceipt(r.data) else { return nil }
        return .msid(msid)
    }

    /// 测试曲,或测试期开关开着(`ScrobbleHold`):不往 ListenBrainz 发正在播放。读租约文件在后台。
    private nonisolated static func testPlaybackHeld(artist: String, title: String) async -> Bool {
        if ScrobbleHold.isTestTrack(artist: artist, title: title) { return true }
        let url = LyrimusePaths.configFile(ScrobbleHold.fileName)
        let leases = await Task.detached(priority: .userInitiated) { ScrobbleHold.leases(from: FileIO.read(url)) }.value
        let now = Int64(Date().timeIntervalSince1970)
        return leases.contains { $0.until > now }
    }

    private nonisolated static func write(_ ref: ListenBrainzFeedback.RecordingRef, loved: Bool, endpoint ep: ListenBrainzEndpoint,
                                          limiter: ListenBrainzRateLimiter) async -> Bool {
        guard let url = ListenBrainzFeedback.submitURL(root: ep.root) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("Token " + ep.token, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = ListenBrainzFeedback.submitBody(ref, loved: loved)
        guard case .success(let r) = await ListenBrainzStatsService.send(req, operation: loved ? "feedback-love" : "feedback-unlove",
                                                                        limiter: limiter) else { return false }
        if !(200..<300).contains(r.status) {
            logger.notice("listenbrainz: feedback write http \(r.status, privacy: .public)")
            return false
        }
        return true
    }

    // MARK: - 最近记录的行

    /// 这几行喜欢了没有:一次最多问 `ListenBrainzFeedback.maxBatch` 个号。读过、还没过期的不再问(`ListenBrainzFeedback.rowsToRead`)。
    func loadRows(_ rows: [ListeningRecentTrack]) {
        guard debugPreview == nil, let ep = stats.endpoint else { return }
        let refs = ListenBrainzFeedback.rowsToRead(
            rows.compactMap { ListenBrainzFeedback.rowRef(mbid: $0.recordingMBID, msid: $0.recordingMSID) }.filter { !rowsLoading.contains($0) },
            readAt: rowReadAt, now: Date())
        guard !refs.isEmpty else { return }
        rowsLoading.formUnion(refs)
        let user = rowsUser
        let limiter = stats.limiter
        Task { [weak self] in
            let scores = await ListenBrainzStatsService.fetch(
                ListenBrainzFeedback.readURL(root: ep.root, user: ep.user, refs: refs),
                operation: "feedback-read", limiter: limiter, parse: { ListenBrainzFeedback.parseScores($0) })
            guard let self, self.rowsUser == user else { return }
            self.rowsLoading.subtract(refs)
            guard case .success(let s) = scores else { return }
            let now = Date()
            for (r, v) in ListenBrainzFeedback.rowStates(asked: refs, scores: s, touchedAt: self.rowTouchedAt, now: now) { self.rowLoved[r] = v }
            for r in refs { self.rowReadAt[r] = now }
        }
    }

    /// 手动刷新:这几行的状态都当没读过、马上重读(显示着的先留着,读回来再换)。
    func reloadRows(_ rows: [ListeningRecentTrack]) {
        for r in rows.compactMap({ ListenBrainzFeedback.rowRef(mbid: $0.recordingMBID, msid: $0.recordingMSID) }) { rowReadAt[r] = nil }
        loadRows(rows)
    }

    /// 本机改了一行的状态(点喜欢、写失败回滚):记下时刻,窗口内读回来的不盖它。
    private func setRow(_ r: ListenBrainzFeedback.RecordingRef, _ loved: Bool) {
        rowLoved[r] = loved
        rowTouchedAt[r] = Date()
    }

    func isRowLoved(_ row: ListeningRecentTrack) -> Bool? {
        if let preview = debugPreview, row.id == stats.recent.first?.id { return preview == .loved }
        return ListenBrainzFeedback.rowRef(mbid: row.recordingMBID, msid: row.recordingMSID).flatMap { rowLoved[$0] }
    }

    /// 翻转一行。跟当前这一首是同一个号时那边跟着改。
    func toggleRow(_ row: ListeningRecentTrack) {
        guard let r = ListenBrainzFeedback.rowRef(mbid: row.recordingMBID, msid: row.recordingMSID) else { return }
        if debugPreview != nil {
            rowLoved[r] = !(rowLoved[r] ?? false)
            return
        }
        guard let ep = stats.endpoint, !ep.token.isEmpty else { return }
        let newValue = !(rowLoved[r] ?? false)
        setRow(r, newValue)
        let allowed = stats.allowsWrites(to: ep)
        let previous = rowWriteChain
        let limiter = stats.limiter
        // 行上的写也算进 pendingWrites:同一首时成功会改 loved,读回来的旧状态别盖过它。
        pendingWrites += 1
        rowWriteChain = Task { [weak self] in
            await previous?.value
            let ok = allowed ? await Self.write(r, loved: newValue, endpoint: ep, limiter: limiter) : false
            guard let self else { return }
            defer {
                self.pendingWrites -= 1
                if self.pendingWrites == 0 { self.loadIfNeeded() }
            }
            if ok {
                if self.ref == r {
                    self.loved = newValue
                    if newValue { self.lovedRefs.insert(r) } else { self.lovedRefs.remove(r) }
                }
                return
            }
            self.setRow(r, !newValue)
            ListeningFailureBeep.play()
        }
    }

    // MARK: - 调试

    /// `debug/listenbrainz-love?state=loved|unloved|failed|auto`:当前这一首当作已喜欢 / 没喜欢 / 上次写失败;只改内存,盖着时点喜欢只翻这份状态。
    func setDebugPreview(_ preview: ListenBrainzLovePreview?) {
        debugPreview = preview
        switch preview {
        case .loved?:
            loved = true
            failed = false
        case .unloved?:
            loved = false
            failed = false
        case .failed?:
            loved = false
            failed = true
        case nil:
            loved = nil
            failed = false
            loadedTarget = nil
            loadIfNeeded()
        }
    }

    var debugState: [String: Any] {
        [
            "canWrite": canWrite,
            "target": target.map { "\($0.artist) - \($0.title)" as Any } ?? NSNull(),
            "loved": loved.map { $0 as Any } ?? NSNull(),
            "failed": failed,
            "ref": ref.map { $0.description as Any } ?? NSNull(),
            "refSource": refSource.map { $0.rawValue as Any } ?? NSNull(),
            "rowsKnown": rowLoved.count,
            "rowsLoved": rowLoved.values.filter { $0 }.count,
            "preview": debugPreview.map { $0.rawValue as Any } ?? NSNull(),
            "consumers": consumers,
        ]
    }
}

/// 「喜欢」打到哪个服务、此刻什么状态:歌词窗口「⋯」、灵动岛快捷操作、网页歌词只认它。只打到
/// 统计来源那一边(`ListeningStatsHub.currentService`,`ListeningLoveRouting`),那一边写不了时不给喜欢。界面上的文案带服务名
/// (「在 Last.fm 上喜欢」/「在 ListenBrainz 上喜欢」),看得出打到哪边。见 12 章决策 127。
@MainActor
final class ListeningLoveCoordinator: ObservableObject {
    static let shared = ListeningLoveCoordinator()

    /// 打到哪一边;nil = 不给喜欢。
    @Published private(set) var service: ListeningService?
    /// 能点(有服务、在放歌)。
    @Published private(set) var available = false
    @Published private(set) var loved: Bool?
    /// 上一次写没成(ListenBrainz;Last.fm 那边失败只响一声翻回)。
    @Published private(set) var failed = false

    private var consumers = 0
    private var retained: ListeningService?
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        let hub = ListeningStatsHub.shared
        let lastfm = LastfmLoveModel.shared
        let lb = ListenBrainzLoveModel.shared
        hub.$currentService.map { _ in () }
            .merge(with: lastfm.objectWillChange.map { _ in () },
                   lb.objectWillChange.map { _ in () },
                   ConfigStore.shared.objectWillChange.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.recompute() }
            .store(in: &cancellables)
        recompute()
    }

    func retain() {
        consumers += 1
        if consumers == 1 { moveRetain(to: service) }
    }

    func release() {
        consumers = max(0, consumers - 1)
        if consumers == 0 { moveRetain(to: nil) }
    }

    func toggle() {
        switch service {
        case .lastfm: LastfmLoveModel.shared.toggle()
        case .listenBrainz: ListenBrainzLoveModel.shared.toggle()
        case nil: break
        }
    }

    /// 「⋯」、网页歌词那一行和灵动岛键的说明:带服务名。
    static func title(service: ListeningService, loved: Bool) -> String {
        switch service {
        case .lastfm: return L10n.t(loved ? "已在 Last.fm 上喜欢" : "在 Last.fm 上喜欢")
        case .listenBrainz: return L10n.t(loved ? "已在 ListenBrainz 上喜欢" : "在 ListenBrainz 上喜欢")
        }
    }

    static func failureNote(_ service: ListeningService) -> String {
        String(format: L10n.t("未能同步到 %@"), service == .lastfm ? "Last.fm" : "ListenBrainz")
    }

    private func recompute() {
        let lastfm = LastfmLoveModel.shared
        let lb = ListenBrainzLoveModel.shared
        let next = ListeningLoveRouting.service(statsSource: ListeningStatsHub.shared.currentService,
                                                lastfmCanWrite: LastfmLoveModel.credentials() != nil,
                                                listenBrainzCanWrite: lb.canWrite)
        if next != service {
            service = next
            if consumers > 0 { moveRetain(to: next) }
        }
        let nextAvailable: Bool
        let nextLoved: Bool?
        let nextFailed: Bool
        switch next {
        case .lastfm:
            nextAvailable = lastfm.target != nil
            nextLoved = lastfm.loved
            nextFailed = false
        case .listenBrainz:
            nextAvailable = lb.target != nil || lb.debugPreview != nil
            nextLoved = lb.loved
            nextFailed = lb.failed
        case nil:
            nextAvailable = false
            nextLoved = nil
            nextFailed = false
        }
        if nextAvailable != available { available = nextAvailable }
        if nextLoved != loved { loved = nextLoved }
        if nextFailed != failed { failed = nextFailed }
    }

    /// 读状态的需求只挂在打得到的那一边(`retain` / `release` 成对)。
    private func moveRetain(to next: ListeningService?) {
        guard next != retained else { return }
        switch retained {
        case .lastfm: LastfmLoveModel.shared.release()
        case .listenBrainz: ListenBrainzLoveModel.shared.release()
        case nil: break
        }
        retained = next
        switch next {
        case .lastfm: LastfmLoveModel.shared.retain()
        case .listenBrainz: ListenBrainzLoveModel.shared.retain()
        case nil: break
        }
    }

    var debugState: [String: Any] {
        [
            "service": service.map { $0.rawValue as Any } ?? NSNull(),
            "available": available,
            "loved": loved.map { $0 as Any } ?? NSNull(),
            "failed": failed,
            "consumers": consumers,
            "listenBrainz": ListenBrainzLoveModel.shared.debugState,
        ]
    }
}

/// 写喜欢没成时响一声(静默翻回去看着像点了没反应)。本机验证走真的失败路径时可以压住:`debug:deepLinks` 开着、且
/// `debug:muteFailureBeep` 为真(`debug/failure-beep?mute=1`)时不响。见 12 章决策 128。
enum ListeningFailureBeep {
    static let muteKey = "debug:muteFailureBeep"

    @MainActor
    static func play() {
        let d = UserDefaults.standard
        if d.bool(forKey: DebugDeepLinks.enabledKey), d.bool(forKey: muteKey) { return }
        NSSound.beep()
    }
}
