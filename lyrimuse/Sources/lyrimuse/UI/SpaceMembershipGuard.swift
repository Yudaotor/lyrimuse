import AppKit
import LyrimuseCore
import os

/// 「所有桌面」常驻窗口(悬浮歌词、迷你窗)切桌面后的轻量补救:窗口在屏上、却不在当前桌面时,把它自己的
/// `collectionBehavior` 去掉再加上,然后 `orderFrontRegardless`。`.canJoinAllSpaces` 的窗口正常一直在当前桌面,
/// 这里不会动手。灵动岛不用这个,走换窗口那条(`NotchLyricsWindowController.replacePanelForActiveSpace`)。见 05 章决策 188。
@MainActor
final class SpaceMembershipGuard {
    private static let log = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "space-guard")
    /// 活着的各份,`debug/space-recover` 逐个查。
    private static let live = NSHashTable<SpaceMembershipGuard>.weakObjects()

    private weak var window: NSWindow?
    private let name: String
    private let hidesInFullScreen: () -> Bool
    private var observer: NSObjectProtocol?
    private var work: DispatchWorkItem?

    /// `hidesInFullScreen` 读这扇窗「全屏时隐藏」的现值,定切桌面后隔多久查(`NotchVisibility.spaceRecoveryDelay`)。
    init(window: NSWindow, name: String, hidesInFullScreen: @escaping () -> Bool) {
        self.window = window
        self.name = name
        self.hidesInFullScreen = hidesInFullScreen
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule() }
        }
        Self.live.add(self)
    }

    deinit {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        work?.cancel()
    }

    /// 窗口放掉时调:摘通知、撤掉排着的那次检查。
    func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        work?.cancel()
        work = nil
        Self.live.remove(self)
    }

    private func schedule() {
        work?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.check(force: false) }
        }
        self.work = work
        let delay = NotchVisibility.spaceRecoveryDelay(hidesInFullScreen: hidesInFullScreen())
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// `force` 当作不在当前桌面。窗口没在屏上(关着、被显隐规则 `orderOut` 藏着)时不动。
    private func check(force: Bool) {
        work = nil
        guard let window, window.isVisible, force || !window.isOnActiveSpace else { return }
        let behavior = window.collectionBehavior
        window.collectionBehavior = []
        window.collectionBehavior = behavior
        window.orderFrontRegardless()
        Self.log.notice("space reassert window=\(self.name, privacy: .public) force=\(force, privacy: .public) onActiveSpace=\(window.isOnActiveSpace, privacy: .public)")
    }

    /// `debug/space-recover`:各份当场查一次。
    static func debugCheckAll(force: Bool) {
        for guardian in live.allObjects { guardian.check(force: force) }
    }
}
