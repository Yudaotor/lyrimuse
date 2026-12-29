import AppKit
import Combine
import LyrimuseCore

/// 编辑台「重置 ▾」和「全部设置」抽屉里「恢复默认」管的那几套设置。歌词窗口完整、迷你各一套。
@MainActor
enum StyleResetForm: CaseIterable {
    case overlay, notch, menuBar, touchBar, lyricsWindow, lyricsWindowMini, liveActivityCard, liveActivityPill

    fileprivate func restoreDefaults() {
        switch self {
        case .overlay: OverlayStyleDefaults.restoreTextAndColors()
        case .notch:
            // 手调过、没存成预设的那套留一份「之前的自定义」,同点「默认」预设卡。
            UnsavedNotchPresetSnapshot.keeping(AppSettings.shared) { NotchStyleDefaults.restoreDefaults() }
        case .menuBar: MenuBarStyleDefaults.restoreDefaults()
        case .touchBar: TouchBarStyleDefaults.restoreDefaults()
        case .lyricsWindow: LyricsWindowStyleDefaults.restoreDefaults(mini: false)
        case .lyricsWindowMini: LyricsWindowStyleDefaults.restoreDefaults(mini: true)
        case .liveActivityCard: LiveActivityCardDefaults.restoreDefaults()
        case .liveActivityPill: LiveActivityPillDefaults.restoreDefaults()
        }
    }

    /// 一次写一整套。灵动岛的几何等写完只算一次(`NotchLyricsWindowController.batchingGeometry`)。
    fileprivate func writing(_ body: () -> Void) {
        guard self == .notch else { return body() }
        NotchLyricsWindowController.batchingGeometry(expandedWidth: CGFloat(AppSettings.shared.notchExpandedContentWidth), body)
    }

    fileprivate var fields: [StyleResetField] {
        switch self {
        case .overlay: return OverlayStyleDefaults.resetFields
        case .notch: return NotchStyleDefaults.resetFields
        case .menuBar: return MenuBarStyleDefaults.resetFields
        case .touchBar: return TouchBarStyleDefaults.resetFields
        case .lyricsWindow: return LyricsWindowStyleDefaults.resetFields
        case .lyricsWindowMini: return LyricsWindowStyleDefaults.miniResetFields
        case .liveActivityCard: return LiveActivityCardDefaults.resetFields
        case .liveActivityPill: return LiveActivityPillDefaults.resetFields
        }
    }
}

/// 恢复默认会改的一项设置。各套的 `resetFields` 要跟它的恢复函数写的那些逐项对上(selftest settings-surfaces 组守着)。
@MainActor
struct StyleResetField {
    fileprivate let capture: @MainActor (AppSettings) -> StyleResetValue

    init<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<AppSettings, T>) {
        capture = { settings in
            let value = settings[keyPath: keyPath]
            return StyleResetValue(isCurrent: { $0[keyPath: keyPath] == value },
                                   write: { if $0[keyPath: keyPath] != value { $0[keyPath: keyPath] = value } })
        }
    }
}

/// 一项设置在某一刻的值。
@MainActor
private struct StyleResetValue {
    let isCurrent: @MainActor (AppSettings) -> Bool
    let write: @MainActor (AppSettings) -> Void
}

/// 恢复默认之后能撤销的那一次,每套各记一份,只在内存里。
///
/// 这一套里任何一项又被改过(不管从哪改的)、离开这一段、关掉设置窗口,就作废;恢复默认什么都没改时不记。撤销把这次改掉的
/// 每一项、连同恢复时另外写的键(两份「之前的自定义」草稿)放回去,原来没存过的键删掉;恢复之后又被别处写过的键不碰。见 14 章决策 397。
@MainActor
final class StyleResetUndo: ObservableObject {
    static let shared = StyleResetUndo()

    private struct Record {
        let before: [StyleResetValue]
        let after: [StyleResetValue]
        /// 恢复默认动过的偏好键 → 之前和之后存着的值(nil = 没有这个键)。
        let stored: [String: (before: Any?, after: Any?)]
    }

    @Published private var records: [StyleResetForm: Record] = [:]
    private var observer: AnyCancellable?
    private var closeObserver: AnyCancellable?

    private init() {}

    func canUndo(_ form: StyleResetForm) -> Bool { records[form] != nil }

    /// 工具栏那颗和抽屉那一行都走这里。
    func restoreDefaults(_ form: StyleResetForm) {
        let settings = AppSettings.shared
        let before = form.fields.map { $0.capture(settings) }
        let storedBefore = Self.storedPreferences()
        form.writing { form.restoreDefaults() }
        if before.allSatisfy({ $0.isCurrent(settings) }) {
            records[form] = nil
        } else {
            let storedAfter = Self.storedPreferences()
            var stored: [String: (before: Any?, after: Any?)] = [:]
            for key in Set(storedBefore.keys).union(storedAfter.keys)
            where !Self.same(storedBefore[key], storedAfter[key]) {
                stored[key] = (storedBefore[key], storedAfter[key])
            }
            records[form] = Record(before: before, after: form.fields.map { $0.capture(settings) }, stored: stored)
        }
        syncObserver()
    }

    func undo(_ form: StyleResetForm) {
        guard let record = records.removeValue(forKey: form) else { return }
        syncObserver()
        let settings = AppSettings.shared
        // 作废的检查晚一拍,这里当场再核一次。
        guard record.after.allSatisfy({ $0.isCurrent(settings) }) else { return }
        let storedNow = Self.storedPreferences()
        form.writing { for value in record.before { value.write(settings) } }
        for (key, value) in record.stored where Self.same(storedNow[key], value.after) {
            if let value = value.before { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    /// 离开这一段、关掉设置窗口时。
    func forgetAll() {
        guard !records.isEmpty else { return }
        records = [:]
        syncObserver()
    }

    /// 有记录时才盯设置和设置窗口。`objectWillChange` 发在写入之前,挪到下一拍再比。
    private func syncObserver() {
        guard !records.isEmpty else {
            observer = nil
            closeObserver = nil
            return
        }
        guard observer == nil else { return }
        observer = AppSettings.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.dropChanged() } }
        closeObserver = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)
            .compactMap { ($0.object as? NSWindow)?.identifier?.rawValue }
            .filter { TelemetryHang.windowTag(identifier: $0) == "settings" }
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.forgetAll() } }
    }

    private func dropChanged() {
        let settings = AppSettings.shared
        let changed = records.filter { !$0.value.after.allSatisfy { $0.isCurrent(settings) } }.keys
        guard !changed.isEmpty else { return }
        for form in changed { records[form] = nil }
        syncObserver()
    }

    private static func storedPreferences() -> [String: Any] {
        let domain = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
        return domain.filter { $0.key.hasPrefix("np:") }
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?): return (a as AnyObject).isEqual(b)
        default: return false
        }
    }
}
