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
@MainActor
final class ListenBrainzSubmitStatusWatcher: ObservableObject {
    static let shared = ListenBrainzSubmitStatusWatcher()

    @Published private(set) var info: ListenBrainzSubmitStatus.Info?
    @Published private(set) var fileInfo: ListenBrainzSubmitStatus.Info?
    /// 第一次后台读已经落下。
    @Published private(set) var loaded = false

    private let file = MTimeCachedFile(url: LyrimusePaths.configFile(ListenBrainzSubmitStatus.fileName),
                                       parse: ListenBrainzSubmitStatus.parse)
    private let reads = SingleFlightBackgroundRead<ListenBrainzSubmitStatus.Info?>()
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
        reads.start(read: { file.read() }) { [weak self] next in
            guard let self else { return }
            self.rawFileInfo = next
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

    private func publish() {
        let fromFile = ListenBrainzSubmitStatus.shown(rawFileInfo, dismissedSince: dismissedSince)
        let shown = ListenBrainzSubmitStatus.shown(debugOverride, dismissedSince: dismissedSince) ?? fromFile
        if fromFile != fileInfo { fileInfo = fromFile }
        if shown != info { info = shown }
    }
}
