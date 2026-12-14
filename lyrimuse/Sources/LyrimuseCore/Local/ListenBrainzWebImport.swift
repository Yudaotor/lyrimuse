import Foundation

/// ListenBrainz 网站自己的 Last.fm 导入器:导出网站下拉的第三项,和点了之后「建议」分组里的五步引导。
/// 导入器关联后一直抓新收听,导进来的跟 Lyrimuse 交的同一秒、不带时长,LB 存成两条;所以只给 ListenBrainz 上还没几条收听的账号,
/// 并且引导用户先暂停提交、追上后在网站断开、再补交本机记录。每一步按 `services`(连没连着)和 `latest-import`(导到哪)换下一步。
/// 见 12 章决策 180。
public enum ListenBrainzWebImport {
    /// ListenBrainz 上收听总数不超过这个数才给这一项(总数含别的客户端交的,它们同样会被导入器再记一份)。
    public static let maxListens = 200
    /// 引导在走着的账号(小写用户名);没有 = 没在引导。
    public static let guideUserKey = "np:listenBrainzWebImportGuideUser"
    /// 这次引导里查到过网站连着 Last.fm(第 2 步做完了)。
    public static let guideLinkedKey = "np:listenBrainzWebImportGuideLinked"
    public static let stepCount = 5

    /// 导出网站下拉里给不给这一项:连着 ListenBrainz(有令牌)、知道收听总数且不超过门槛、网站没在从 Last.fm 导入、没在引导。
    public static func offered(listenBrainzLinked: Bool, listenCount: Int?, websiteImportsLastfm: Bool, guiding: Bool) -> Bool {
        guard listenBrainzLinked, !websiteImportsLastfm, !guiding, let listenCount else { return false }
        return listenCount <= maxListens
    }

    public enum Step: String, CaseIterable, Sendable {
        /// 在 Lyrimuse 暂停提交到 ListenBrainz。
        case pause
        /// 去网站关联 Last.fm、起点留空。
        case connect
        /// 等网站导到 Synced。
        case waitSync
        /// 追上了,在网站断开。
        case disconnect
        /// 断开了,恢复提交。
        case resume
        /// 提交开着,补交暂停期间的收听。
        case backfill

        /// 第几步(1 起);恢复提交和补交同属第 5 步。
        public var number: Int {
            switch self {
            case .pause: return 1
            case .connect: return 2
            case .waitSync: return 3
            case .disconnect: return 4
            case .resume, .backfill: return 5
            }
        }
    }

    /// 此刻在哪一步;nil = 走完了(断开了、提交开着、没有待补交)。
    /// `linked`:网站此刻连没连着 Last.fm(nil = 还没查成,当作跟上次一样);`seenLinked`:这次引导里查到过连着;
    /// 连着时提交又开着就退回第 1 步(每首两条)。
    public static func step(submitting: Bool, linked: Bool?, seenLinked: Bool, status: ListenBrainzServices.LatestImport?,
                            backfillPending: Int?, backfillRunning: Bool) -> Step? {
        let connected = linked ?? seenLinked
        if connected {
            if submitting { return .pause }
            return status?.state == .synced ? .disconnect : .waitSync
        }
        guard seenLinked else { return submitting ? .pause : .connect }
        guard submitting else { return .resume }
        if backfillRunning || (backfillPending ?? 1) > 0 { return .backfill }
        return nil
    }

    /// 导入进度那一句该说什么。
    public enum Progress: Equatable, Sendable {
        /// 还没开始(排着队,或刚关联)。
        case waiting
        /// 导着:已导入几次、导到哪一刻(nil = 还没有)。
        case importing(count: Int, latest: Int64?)
        /// 追上了。
        case synced(count: Int)
        /// 出错,带导入器的原话(空 = 没说)。
        case failed(String)
    }

    public static func progress(_ status: ListenBrainzServices.LatestImport?) -> Progress {
        guard let status else { return .waiting }
        if status.failed { return .failed(status.errorMessage ?? "") }
        switch status.state {
        case .synced?: return .synced(count: status.count)
        case .importing?: return .importing(count: status.count, latest: status.latest)
        case .error?, .other?, nil: return status.count > 0 ? .importing(count: status.count, latest: status.latest) : .waiting
        }
    }
}

/// `debug/listenbrainz-web-import?state=…`:在内存里盖掉网站导入那一套输入(收听总数、网站连着的服务、导入进度、提交开关、引导走到哪、
/// 待补交),不写偏好、不发请求、不拨真开关。`auto` = 交还(nil)。
public enum ListenBrainzWebImportPreview: String, CaseIterable, Sendable {
    /// 下拉里有第三项(LB 上 40 条)。
    case offered
    /// 收听多(5000 条),下拉里没有第三项。
    case crowded
    case pause
    case connect
    /// 关联了,还没开始导。
    case queued
    case importing
    case synced
    case error
    case resume
    case backfill
    /// 没走引导、网站连着 Last.fm 导入、这边提交开着:重复提示带暂停按钮和进度。
    case twice

    public struct Inputs: Equatable, Sendable {
        public var listenCount: Int
        public var services: Set<String>
        public var guiding: Bool
        public var seenLinked: Bool
        public var submitting: Bool
        public var status: ListenBrainzServices.LatestImport?
        public var backfillPending: Int
    }

    public var inputs: Inputs {
        let now: Int64 = 1_765_000_000
        let lastfm: Set<String> = [ListenBrainzServices.lastfm]
        let importing = ListenBrainzServices.LatestImport(state: .importing, count: 3200, latest: now - 400 * 86_400)
        let synced = ListenBrainzServices.LatestImport(state: .synced, count: 12_480, latest: now - 3600)
        switch self {
        case .offered:
            return Inputs(listenCount: 40, services: [], guiding: false, seenLinked: false, submitting: true, status: nil, backfillPending: 0)
        case .crowded:
            return Inputs(listenCount: 5000, services: [], guiding: false, seenLinked: false, submitting: true, status: nil, backfillPending: 0)
        case .pause:
            return Inputs(listenCount: 40, services: [], guiding: true, seenLinked: false, submitting: true, status: nil, backfillPending: 0)
        case .connect:
            return Inputs(listenCount: 40, services: [], guiding: true, seenLinked: false, submitting: false, status: nil, backfillPending: 2)
        case .queued:
            return Inputs(listenCount: 40, services: lastfm, guiding: true, seenLinked: true, submitting: false, status: nil, backfillPending: 3)
        case .importing:
            return Inputs(listenCount: 3240, services: lastfm, guiding: true, seenLinked: true, submitting: false, status: importing,
                          backfillPending: 6)
        case .synced:
            return Inputs(listenCount: 12_520, services: lastfm, guiding: true, seenLinked: true, submitting: false, status: synced,
                          backfillPending: 9)
        case .error:
            return Inputs(listenCount: 1240, services: lastfm, guiding: true, seenLinked: true, submitting: false,
                          status: ListenBrainzServices.LatestImport(state: .error, count: 1200, latest: now - 900 * 86_400,
                                                                    errorMessage: "Last.fm API returned error 29: Rate limit exceeded"),
                          backfillPending: 4)
        case .resume:
            return Inputs(listenCount: 12_520, services: [], guiding: true, seenLinked: true, submitting: false, status: synced, backfillPending: 9)
        case .backfill:
            return Inputs(listenCount: 12_520, services: [], guiding: true, seenLinked: true, submitting: true, status: synced, backfillPending: 9)
        case .twice:
            return Inputs(listenCount: 3240, services: lastfm, guiding: false, seenLinked: false, submitting: true, status: importing,
                          backfillPending: 0)
        }
    }
}
