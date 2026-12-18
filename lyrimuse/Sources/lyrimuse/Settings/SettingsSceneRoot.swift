import AppKit
import LyrimuseCore
import OSLog
import SwiftUI

/// `Settings` 场景的根视图。启动流程里 SwiftUI 按默认开出来、随即当场关掉的那扇设置窗口(14 章决策 62)只挂空壳:
/// 尺寸上下限和标题跟真内容一样,不建分栏、侧栏,不跑 `SettingsView` 的 onAppear。第一次真开设置时才换成
/// `SettingsView`,之后一直是它(关窗放下详情页另由 `ClosedWindowContent` 管)。见 14 章决策 345。
struct SettingsSceneRoot: View {
    @ObservedObject private var gate = SettingsContentGate.shared

    var body: some View {
        if gate.isMounted {
            SettingsView()
        } else {
            SettingsLaunchShell()
        }
    }
}

/// 设置窗口挂没挂真内容。只会从没挂变成挂上。
@MainActor
final class SettingsContentGate: ObservableObject {
    static let shared = SettingsContentGate()
    @Published private(set) var isMounted = false

    /// 开设置的入口在开窗之前调(`MenuBarSceneActions.presentSettings`):窗口这时关着,换内容跟着开窗那一下落地,
    /// 第一帧就是真内容。
    func mount() {
        guard !isMounted else { return }
        isMounted = true
    }
}

private struct SettingsLaunchShell: View {
    var body: some View {
        Color.clear
            .settingsWindowFrame(sidebarWidth: SettingsView.fittedSidebarWidth())
            .navigationTitle(L10n.t("设置"))
            .background(SettingsLaunchDrop())
            .onAppear {
                // 侧栏身份区的头像要联网取、只存在内存里:启动时先取好,第一次开设置时不先画占位再换上头像。
                LastfmAvatarStore.shared.refreshFromConfig()
                // 不经 presentSettings 的入口(引导里的 openSettings、用户直接按主菜单「设置…」)开出这扇窗时当场换成真内容。
                if !LaunchWindowPlan.dropsSettingsWindow(launching: LaunchPhase.isLaunching,
                                                         requested: LaunchPhase.settingsRequested) {
                    SettingsContentGate.shared.mount()
                }
            }
    }
}

/// 启动流程里开出来、没人要过的设置窗口当场关掉。
///
/// 挂进窗口时就补上 `.resizable` / `.miniaturizable`(同 `SettingsWindowConfigurator`,14 章决策 193),别只在真内容上补:
/// SwiftUI 在这之后才给窗口设尺寸存档名、按存档摆窗口,不可调大小的窗口只还原位置、尺寸按空壳的理想尺寸来;
/// 之后挂上的真内容不再改窗口尺寸,关窗时把这个尺寸写回存档,用户拖出来的设置窗口尺寸就丢了(14 章决策 345)。
private struct SettingsLaunchDrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { HookView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class HookView: NSView {
        private static let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "settings-window")
        private let styleKeeper = WindowStyleMaskKeeper(required: [.resizable, .miniaturizable])

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            styleKeeper.attach(to: window)
            guard LaunchWindowPlan.dropsSettingsWindow(launching: LaunchPhase.isLaunching,
                                                       requested: LaunchPhase.settingsRequested) else { return }
            // 先透明、下一拍再关,不闪一下;关完把透明度还原,Settings 场景下次开设置还用这扇窗(14 章决策 62)。
            // 关窗期间不许有窗口动画:开 / 关动画结束时会把透明度还原成动画开始时的 0,盖掉这里设回的 1,
            // 之后再开设置复用的就是一扇看不见的窗(14 章决策 141)。
            let animation = window.animationBehavior
            window.animationBehavior = .none
            window.alphaValue = 0
            DispatchQueue.main.async {
                window.close()
                window.alphaValue = 1
                window.animationBehavior = animation
                Self.logger.notice("launch: default settings window closed before mounting its content")
            }
        }
    }
}
