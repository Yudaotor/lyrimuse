import AppKit
import SwiftUI

/// 设置页里跟着歌走的预览装进自己的托管视图:换句时只有这一块重排,不带着整页设置一起
/// (`SettingsPageColumnLayout` 每次都要把工具栏、开关卡、抽屉全量一遍,见 14 章决策 405)。
///
/// 高度由外面定死、宽度吃满容器给的:里面的内容变高变矮不往外报,只给高度算得出来的预览用。里面再套 `NSHostingController`
/// 的预览(悬浮歌词的换句舞台)装进来没用:它的约束失效照样越过这一层报到窗口根。
/// 环境值不穿过托管视图,`SettingsView` 往下推的那几个在这里逐个转交;那边加了新的键,这里要跟着加。环境对象没有转交,
/// 里面的视图不能用 `@EnvironmentObject`。
struct IsolatedPreview<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        IsolatedPreviewHost(content: content()).frame(height: height)
    }
}

private struct IsolatedPreviewHost<Content: View>: NSViewRepresentable {
    let content: Content

    func makeNSView(context: Context) -> IsolatedPreviewHostingView {
        let view = IsolatedPreviewHostingView(rootView: root(context.environment))
        view.sizingOptions = []
        // 预览滚到标题栏底下时,窗口的安全区不能把里面的内容往下推。
        view.safeAreaRegions = []
        return view
    }

    func updateNSView(_ view: IsolatedPreviewHostingView, context: Context) {
        view.rootView = root(context.environment)
    }

    private func root(_ outer: EnvironmentValues) -> AnyView {
        AnyView(content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.previewHostVisible, outer.previewHostVisible)
            .environment(\.settingsFestival, outer.settingsFestival)
            .environment(\.settingsSegmentsFollowWindow, outer.settingsSegmentsFollowWindow)
            .environment(\.settingsSearchHighlightedTitles, outer.settingsSearchHighlightedTitles)
            .environment(\.settingsSearchPendingDrawer, outer.settingsSearchPendingDrawer)
            .environment(\.colorScheme, outer.colorScheme)
            .environment(\.layoutDirection, outer.layoutDirection)
            .environment(\.locale, outer.locale))
    }
}

private final class IsolatedPreviewHostingView: QuietHostingView<AnyView> {}
