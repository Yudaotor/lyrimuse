import Foundation
import LyrimuseCore

/// 设置页「ListenBrainz」令牌被拒红标、`ListenBrainzAuthNotifier` 的数据源。每 5 秒重读一次引擎的状态文件(按 mtime 缓存,
/// 常态代价是一次 stat),变了才发布。要定时重读的理由同 LastfmMirrorStatusWatcher:引擎删掉文件不在 SwiftUI 的观察体系里。
///
/// 读文件在后台,回到主线程才发布(14 章决策 194)。第一次读完之前 `info` 是 nil、`loaded` 是 false;
/// 要区分「没读到」和「读过、没被拒」的(系统通知)看 `loaded`。
///
/// 两份结论:`fileInfo` 是状态文件本身(扣掉已撤的那一次),系统通知只看它;`info` 给界面,`debug/listenbrainz-link?state=rejected`
/// 的覆盖只盖这一份,不弹通知。
///
/// 同一轮还读待重发队列(`lyrimuse-lb-retry.json`),算侧栏 ListenBrainz 那一行的积压提示(`backlog`,`ListenBrainzRetryQueue.backlog`);
/// `debug/listenbrainz-retry` 只盖这一份。再读引擎的回执文件(`lyrimuse-lb-receipts.json`,`receipts`):喜欢当前这一首用里面的 msid / MBID,
/// 交上一条收听后提前拉统计看它的 `last_listen`。
@MainActor
final class ListenBrainzSubmitStatusWatcher: ObservableObject {
    static let shared = ListenBrainzSubmitStatusWatcher()

    @Published private(set) var info: ListenBrainzSubmitStatus.Info?
    @Published private(set) var fileInfo: ListenBrainzSubmitStatus.Info?
    /// 第一次后台读已经落下。
    @Published private(set) var loaded = false
    /// 待重发队列积压的条数(最早那条排了 30 分钟以上时是全部条数,否则 0)。
    @Published private(set) var backlog = 0
    /// 引擎的 ListenBrainz 回执;没有文件、读不出时 nil。
    @Published private(set) var receipts: ListenBrainzReceipts.File?

    private let file = MTimeCachedFile(url: LyrimusePaths.configFile(ListenBrainzSubmitStatus.fileName),
                                       parse: ListenBrainzSubmitStatus.parse)
    private let retryFile = MTimeCachedFile(url: LyrimusePaths.configFile(ListenBrainzRetryQueue.fileName),
                                            parse: { ListenBrainzRetryQueue.decode($0) })
    private let receiptsFile = MTimeCachedFile(url: LyrimusePaths.configFile(ListenBrainzReceipts.fileName),
                                               parse: ListenBrainzReceipts.parse)
    private let reads = SingleFlightBackgroundRead<(ListenBrainzSubmitStatus.Info?, [ListenBrainzRetryQueue.Entry], ListenBrainzReceipts.File?)>()
    private var fileRetry: [ListenBrainzRetryQueue.Entry] = []
    /// `debug/listenbrainz-retry` 盖上去的队列;nil = 照文件。
    private(set) var retryDebugOverride: [ListenBrainzRetryQueue.Entry]?
    private var timer: Timer?
    private var rawFileInfo: ListenBrainzSubmitStatus.Info?
    private(set) var debugOverride: ListenBrainzSubmitStatus.Info?
    /// 换了 Token 时撤掉的那一次被拒(`since`)。只在内存里:引擎热重读到新 Token 就删文件,启动时也删。
    private(set) var dismissedSince: Int64?

    private init() {
        refresh()
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        t.tolerance = 2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 在后台重读一次,读完值变了才发布;上一次还没读完就什么都不做。
    func refresh() {
        let file = self.file
        let retryFile = self.retryFile
        let receiptsFile = self.receiptsFile
        reads.start(read: { (file.read(), retryFile.read() ?? [], receiptsFile.read()) }) { [weak self] next in
            guard let self else { return }
            self.rawFileInfo = next.0
            self.fileRetry = next.1
            if next.2 != self.receipts { self.receipts = next.2 }
            self.publish()
            if !self.loaded { self.loaded = true }
        }
    }

    /// 换上了一把校验通过的新 Token(或断开):眼下报的那一次被拒当场撤掉,不等引擎删文件。通知跟着 `fileInfo` 撤。
    func dismissRejection() {
        guard let since = info?.since else { return }
        dismissedSince = since
        publish()
    }

    /// `debug/listenbrainz-link?state=rejected` 造一次被拒,nil 撤掉、交还状态文件。不写文件、不弹通知。
    func setDebugOverride(_ info: ListenBrainzSubmitStatus.Info?) {
        debugOverride = info
        publish()
    }

    /// `debug/listenbrainz-retry?count=&minutes=` 造一个积压的队列(`count` 条,最早一条 `minutes` 分钟前入队),nil 撤掉、交还文件。
    func setRetryDebugOverride(count: Int?, minutes: Int) {
        retryDebugOverride = count.map { n in
            let queued = Int64(Date().timeIntervalSince1970) - Int64(minutes) * 60
            return (0..<n).map { ListenBrainzRetryQueue.Entry(queuedAt: queued + Int64($0)) }
        }
        publish()
    }

    private func publish() {
        let queue = retryDebugOverride ?? fileRetry
        let nextBacklog = ListenBrainzRetryQueue.backlog(queue, now: Date())
        if nextBacklog != backlog { backlog = nextBacklog }
        let fromFile = ListenBrainzSubmitStatus.shown(rawFileInfo, dismissedSince: dismissedSince)
        let shown = ListenBrainzSubmitStatus.shown(debugOverride, dismissedSince: dismissedSince) ?? fromFile
        if fromFile != fileInfo { fileInfo = fromFile }
        if shown != info { info = shown }
    }
}
