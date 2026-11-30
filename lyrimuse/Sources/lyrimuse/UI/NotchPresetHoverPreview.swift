import Combine
import Foundation
import LyrimuseCore

/// 编辑台「预设」卡的悬停预览:指针停在一张卡上,编辑台舞台里的预览卡临时画成那套套用之后的样子(含宽度),移开回到当前设置,
/// 点了才真套用。见 05 章「预设」节与 05 章决策 192。
///
/// 卡片(`NotchPresetCard`)报进出,什么时候切由 Core `NotchPresetHoverTiming` 定;切的时候造一份那套的不落盘副本(`look`,
/// `NotchStylePreset.previewLook`),编辑台(`NotchEditorStage`)把它交给预览 chrome。这里只读 `AppSettings.shared`、只写副本,
/// 不写偏好、不碰真灵动岛窗口。浮层关掉、点卡片套用都要 `clear()`。
@MainActor
final class NotchPresetHoverPreview: ObservableObject {
    static let shared = NotchPresetHoverPreview()

    /// 「之前的自定义」那张卡的 id(内置 / 我的预设用各自的 id)。
    static let restoreID = "restore"

    /// 预览此刻读的那份设置;nil = 跟当前设置。
    @Published private(set) var look: AppSettings?
    /// 此刻预览的是哪张卡(`debug/state` 的 `notchPreset.hover`)。
    private(set) var shownID: String?

    private var timing = NotchPresetHoverTiming()
    private var pendingWork: DispatchWorkItem?

    private init() {}

    /// 指针进出一张卡。
    func hover(_ id: String, inside: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard inside else {
            if timing.leave(id, at: now) { publish(nil) }
            return
        }
        switch timing.enter(id, at: now) {
        case .none:
            break
        case .show(let target):
            publish(target)
        case let .wait(target, delay):
            pendingWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.timing.fire(target) else { return }
                self.publish(target)
            }
            pendingWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    /// 不等待直接预览这一张(深链 `debug/notch-preset?hover=`);nil = 清掉。
    func show(_ id: String?) {
        guard let id else {
            clear()
            return
        }
        pendingWork?.cancel()
        timing.show(id)
        publish(id)
    }

    /// 浮层关了、点卡片套用了:回到当前设置,下一次进卡片重新等。
    func clear() {
        pendingWork?.cancel()
        pendingWork = nil
        _ = timing.clear()
        if look != nil || shownID != nil { publish(nil) }
    }

    private func publish(_ id: String?) {
        let next = id.flatMap(Self.look(for:))
        shownID = next == nil ? nil : id
        look = next
    }

    /// 这张卡套用之后的样子,找不到这一套(刚删掉、草稿没了)时 nil。
    private static func look(for id: String) -> AppSettings? {
        let settings = AppSettings.shared
        if id == restoreID { return UnsavedNotchPresetSnapshot.previewLook(settings) }
        return NotchStylePreset.known(settings).first { $0.id == id }?.previewLook(settings)
    }
}
