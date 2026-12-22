import AppKit
import LyrimuseCore
import SwiftUI

// 设置页里那几块预览(悬浮歌词 / 灵动岛 / 歌词窗口)跑的都是真视图,逐字填色、音浪、进度条
// 各有一张按帧刷新的 TimelineView。它们原本只按"在不在播放"停表,而 SwiftUI 不会替被遮住 /
// 最小化 / 在别的桌面上的窗口停 TimelineView(离屏探针实测不可见时仍是 ~63 次/秒,见
// LyricsWindowController 里 occlusionState 那段)—— 设置窗口停在「歌词显示」页、被别的窗口
// 盖住时,预览就一直在白画。真窗口各自按自己的 occlusionState 停表,预览没有自己的窗口,
// 所以由宿主把设置窗口的可见性推下来。

private struct PreviewHostVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// 设置窗口此刻看不看得见。两类读者:嵌在设置页里的预览(看不见就停表),以及设置页各处的定时
    /// 刷新(`settingsPolling`、「关于」页背景动画、歌词库 / 账号页的轮询,看不见就停)。默认 true ——
    /// 真窗口里的同一份视图读到的永远是 true,停不停表照旧由它们自己的可见性信号管。
    var previewHostVisible: Bool {
        get { self[PreviewHostVisibleKey.self] }
        set { self[PreviewHostVisibleKey.self] = newValue }
    }
}

/// 一扇窗口的可见性:系统那一侧(`WindowSurfaceState.occlusionVisible`:遮挡、最小化、切到别的桌面、锁屏都算看不见)与「是不是几乎被别的
/// 窗口整扇盖住」取与。后一项补 occlusionState 的盲区:只要还露着一个像素它就报 .visible,窗口被别的窗口盖得
/// 只剩一条缝时预览和轮询照跑。判据与歌词窗口同一个(`WindowCoverageMonitor`,见 07 章决策 56)。
/// 窗口在屏上时每次重算(遮挡检测每次回调都算)按当下重读遮挡状态,遮挡变化通知记下的值只在窗口不在屏上时用:锁屏前后系统
/// 不一定补发「又看得见了」那一条,只信通知记的值会一直停在看不见(11 章决策 188)。
/// 设置窗口由 `SettingsWindowConfigurator` 接上,「歌词管理」窗口由 `LyricsManagerWindowCapture` 接上。
@MainActor
final class SettingsWindowSurface: ObservableObject {
    @Published private(set) var isVisible = true
    private var occlusionVisible = true
    private var coveredByOthers = false
    private var observer: NSObjectProtocol?
    private var coverageMonitor: WindowCoverageMonitor?
    private(set) weak var window: NSWindow?
    /// 这扇窗的可见时长记进遥测的哪一项(`WindowTimeObserver`);nil 不记。
    private let timeKind: TelemetryWindowTime.Kind?
    /// `debug/manager-visibility` / `debug/settings-visibility` 设的:非 nil 时不看遮挡状态,按它算看不看得见。
    var debugOverride: Bool? {
        didSet { refresh() }
    }

    init(timeKind: TelemetryWindowTime.Kind? = nil) {
        self.timeKind = timeKind
    }

    /// 同一扇窗口重复接是空操作(`updateNSView` 每次重新求值都会调)。
    func attach(_ window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        if let observer { NotificationCenter.default.removeObserver(observer) }
        // 接上时窗口可能还没 orderFront(此时 occlusionState 也是"不可见"),先按可见算,
        // 首次显示后系统会补一次通知。同 LyricsWindowController.attach。
        occlusionVisible = window.isVisible ? WindowSurfaceState.occlusionVisible(window) : true
        coveredByOthers = false
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] note in
            guard let win = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                self?.occlusionVisible = WindowSurfaceState.occlusionVisible(win)
                self?.refresh()
            }
        }
        coverageMonitor?.stop()
        coverageMonitor = WindowCoverageMonitor(window: window) { [weak self] covered in
            self?.coveredByOthers = covered
            self?.refresh()
        }
        refresh()
    }

    private func refresh() {
        if let window, window.isVisible { occlusionVisible = WindowSurfaceState.occlusionVisible(window) }
        let visible = debugOverride ?? (occlusionVisible && !coveredByOthers)
        if isVisible != visible { isVisible = visible }
        if let timeKind { WindowTimeObserver.report(timeKind, visible: visible, window: window, from: self) }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}
