import AppKit
import LyrimuseCore
import SwiftUI

// 统一的"?"帮助按钮——点击弹出一个 popover,放更详细的说明、可选再带一个跳官方文档的
// 链接。用来在设置页面里给"需要多一点背景知识才看得懂"的字段/开关提供按需展开的详情,
// 而不是把所有说明都写成常驻的 caption 挤占页面——常驻 caption 留给"一眼扫过就该知道"
// 的内容,这个按钮留给"需要的时候才点开看"的内容,比如各推送平台具体怎么申请 webhook
// 地址这种一次性操作指引。
struct HelpButton: View {
    let text: String
    var docTitle: String? = nil
    var docURL: URL? = nil

    @State private var isPresented = false
    @Environment(\.settingsControlName) private var rowName

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: "questionmark.circle")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.glassIcon(isOpen: isPresented))
        .accessibilityLabel([rowName, L10n.t("帮助")].compactMap { $0 }.joined(separator: ", "))
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 8) {
                Text(text).font(.callout).lineLimit(nil)
                if let docTitle, let docURL {
                    // 用 Button+NSWorkspace.shared.open 而不是 SwiftUI 的 Link——Link 对
                    // file:// scheme 的 URL 在这个 app 里点了没反应(docURL 指向本地 README.md
                    // 时完全无响应),NSWorkspace.shared.open 是这个项目里已经验证过能正常
                    // 工作的开文件/开链接方式(见 SettingsView.swift「打开歌词文件夹」),对
                    // http(s) 链接同样有效(交给默认浏览器打开),统一用这一种方式两种场景都覆盖。
                    Button(docTitle) { ExternalOpener.open(docURL) }
                        .buttonStyle(.link)
                        .font(.callout)
                }
            }
            .padding(14)
            .frame(width: 280, alignment: .leading)
        }
    }
}

/// 悬停弹说明的三处(QuickHelpLabel、GlassInfoButton、HoverNote)共用的时序。
enum HoverPopoverTiming {
    /// 悬停多久才弹。系统 tooltip 没设过 NSInitialToolTipDelay 时实际观感约 2 秒,
    /// 这里取它的 1/4。
    static let hoverDelay: Duration = .milliseconds(500)
    /// 鼠标移出后延这么久才收。不是手感修饰,是防抖:popover 弹出的一瞬间如果它盖住了
    /// 锚点,底下这个视图会立刻收到 onHover(false) —— 不缓冲一下就会"弹出即消失",
    /// 而且紧接着鼠标又在锚点上,循环闪烁。
    static let closeGrace: Duration = .milliseconds(150)

    /// 鼠标进来 / 出去之后等多久再弹 / 收。
    static func delay(entering: Bool) -> Duration { entering ? hoverDelay : closeGrace }
}

/// 「一段文字 + 一个 ?」一组,**悬停(短延迟)或点问号**都能弹出说明。
///
/// 跟上面 HelpButton 的分工:那个只认点击,用在设置页里"需要时才展开"的长说明上;
/// 这个是给行内那种"扫一眼数字、想知道它怎么来的"场景 —— 悬停就该出,点一下也该出。
///
/// # 为什么不用 .help()
///
/// `.help()` 落到 NSView.toolTip,延迟由 NSToolTipManager **全局**控制,没有按控件调整的
/// API(唯一的调节点 NSInitialToolTipDelay 是 app 级的,会把整个 App 的所有 tooltip 一起
/// 改掉);而且它只认悬停,点击对它没有任何意义。现象是的两件事(出得太慢、想点一下就出)
/// 在 .help() 上一个都做不到,只能自己拿 onHover + popover 做。
struct QuickHelpLabel<Content: View>: View {
    let text: String
    @ViewBuilder let content: () -> Content

    @State private var isPresented = false
    /// 这次是点开的(而不是悬停出来的)。点开的要一直留着,等用户点别处才收 ——
    /// 悬停出来的那种鼠标一移开就该收,是两套语义。
    @State private var pinnedByClick = false
    @State private var hoverTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 3) {
            content()
            Image(systemName: "questionmark.circle")
                .foregroundStyle(.tertiary)
                // 图标本身太小不好点,把可点区域撑成整个方框。
                .contentShape(Rectangle())
                .onTapGesture {
                    hoverTask?.cancel()
                    pinnedByClick = true
                    isPresented = true
                }
                .accessibilityLabel(L10n.t("帮助"))
                .accessibilityHint(text)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { pinnedByClick = true; isPresented = true }
        }
        // 悬停区是**整组**(数字 + 问号),跟改造前 .help() 挂的范围一致,不缩水;
        // 点击区只有问号 —— 这一组在候选列表的 List 行里,整组吃掉点击的话就点不动
        // 行选中了,而点一个问号图标本来就不像是在"选这一行"。
        .onHover { inside in
            hoverTask?.cancel()
            hoverTask = Task {
                try? await Task.sleep(for: HoverPopoverTiming.delay(entering: inside))
                guard !Task.isCancelled else { return }
                if inside {
                    isPresented = true
                } else if !pinnedByClick {
                    isPresented = false
                }
            }
        }
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            Text(text)
                .font(.callout)
                // 分数明细是一列对齐的数字,等宽数字读起来才是一列。
                .monospacedDigit()
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(width: 280, alignment: .leading)
        }
        // 用户点别处把 popover 关掉之后,下一次悬停要能正常走"移开就收"那套。
        .onChange(of: isPresented) { _, shown in
            if !shown { pinnedByClick = false }
        }
        // @State 里的 Task 不会随视图消失自动取消,而这一组住在会滚动复用的 List 行里 ——
        // 不收的话,滚过去之后那条计时器还会醒来往一个已经不在屏幕上的行上设状态。
        .onDisappear { hoverTask?.cancel() }
    }
}

/// 一颗玻璃小圆钮(默认 ⓘ),悬停或点击弹出一句说明。时序与「点开的一直留着」同 `QuickHelpLabel`。
/// `warning` 为真时换成橙色感叹号,说明那一处有东西没显示出来、点开看为什么。
/// `actions` 是说明下面一排按钮,参数是收起浮层的动作;指针移进浮层也算还在悬停,不然移过去点按钮之前浮层就收了。
/// `debug/hover-note?q=` 匹配 `text` 时直接弹出、当作点开的(14 章决策 205)。
struct GlassInfoButton<Actions: View>: View {
    let text: String
    var warning = false
    /// 圆钮直径;跟 12pt 小字排在一行时用 18,别撑高那一行。
    var diameter: CGFloat = 22
    var popoverWidth: CGFloat = 260
    @ViewBuilder var actions: (_ close: @escaping () -> Void) -> Actions

    @State private var isPresented = false
    @State private var pinnedByClick = false
    @State private var hoverTask: Task<Void, Never>?
    @State private var anchorHovered = false
    @State private var popoverHovered = false
    /// `debug/hover-note` 点到了这条说明。
    @State private var debugForced = false

    var body: some View {
        Button {
            hoverTask?.cancel()
            pinnedByClick = true
            isPresented = true
        } label: {
            Image(systemName: warning ? "exclamationmark" : "info")
                .font(.system(size: diameter * 0.43, weight: .bold))
                .foregroundStyle(warning ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
        }
        .buttonStyle(SettingsGlassHoverButtonStyle(isOpen: isPresented, pressScale: 0.9))
        .settingsCardBackground(cornerRadius: diameter / 2)
        .accessibilityLabel(text)
        .onHover { anchorHovered = $0; scheduleHover() }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            // 弹层继承挂它那个视图的环境:按钮常跟标签、数字排在一行、整行设了 lineLimit(1) 和次要色,不放开的话说明被截成一行。
            // 说明按换行分段,段间留一点空:一段折成两行时跟下一段分得开。
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, paragraph in
                        Text(paragraph)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if Actions.self != EmptyView.self {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        actions { isPresented = false }
                    }
                    .font(.callout)
                    .settingsGlassButtons()
                    .buttonBorderShape(.capsule)
                }
            }
            .padding(12)
            .frame(maxWidth: popoverWidth, alignment: .leading)
            .onHover { popoverHovered = $0; scheduleHover() }
        }
        .onChange(of: isPresented) { _, shown in
            if !shown { pinnedByClick = false; popoverHovered = false; debugForced = false }
        }
        .onAppear { applyDebugQuery(DebugDeepLinks.hoverNoteQuery) }
        .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.hoverNoteNotification)) { note in
            applyDebugQuery(note.object as? String ?? "")
        }
        .onDisappear { hoverTask?.cancel() }
    }

    /// 指针在圆钮或浮层上算悬停,两处都离开才收(点开的不收)。
    private func scheduleHover() {
        let inside = anchorHovered || popoverHovered
        hoverTask?.cancel()
        hoverTask = Task {
            try? await Task.sleep(for: HoverPopoverTiming.delay(entering: inside))
            guard !Task.isCancelled else { return }
            if inside {
                isPresented = true
            } else if !pinnedByClick {
                isPresented = false
            }
        }
    }

    private func applyDebugQuery(_ query: String) {
        if !query.isEmpty, text.contains(query) {
            debugForced = true
            pinnedByClick = true
            isPresented = true
        } else if debugForced {
            isPresented = false
        }
    }
}

extension GlassInfoButton where Actions == EmptyView {
    init(text: String, warning: Bool = false) {
        self.init(text: text, warning: warning) { _ in EmptyView() }
    }
}

/// 悬停一会儿在控件下面弹一句说明,移开就收。给点击另有用途、挂不了问号的控件用(选播放器的卡片:点一下是勾选)。
///
/// 不用 `.help()`:系统 tooltip 只在前台 App 的窗口上弹,lyrimuse 是 LSUIElement,设置窗口开着而前台是别的 App
/// 时悬停什么都不出(见 14 章「选择播放器」改版那条下的小条)。时序同 `QuickHelpLabel`。
///
/// text 为 nil 时不弹。悬停和气泡始终挂着:按 text 有无换成两套视图的话,text 一变控件就被当成新视图重建。
///
/// 不能只信 onHover:App 不在前台时收不到鼠标移动,「离开」偶尔会丢(指针擦过控件停在旁边,气泡照弹、一直挂着)。
/// 到点先按锚点在屏幕上的位置核对指针还在不在,弹出后每 0.25 秒再核对一次,不在就收。见 14 章决策 118。
private struct HoverNote: ViewModifier {
    let text: String?
    let arrowEdge: Edge
    /// 鼠标停够了、还没移开。弹不弹每次刷新时按当下的 text 算,别在计时到点那一刻定:计时期间点一下卡片会改它的
    /// 状态,说明可能随之变成没有,到点时手里那份 text 已经过期。
    @State private var hovering = false
    @State private var hoverTask: Task<Void, Never>?
    @State private var anchor = HoverAnchor()
    /// `debug/hover-note` 点到了这条说明:不看指针,气泡一直挂着。
    @State private var debugForced = false

    private func matchesDebugQuery(_ query: String) -> Bool {
        !query.isEmpty && (text?.contains(query) ?? false)
    }

    func body(content: Content) -> some View {
        content
            .background(HoverAnchorView(anchor: anchor))
            .onAppear { debugForced = matchesDebugQuery(DebugDeepLinks.hoverNoteQuery) }
            .onReceive(NotificationCenter.default.publisher(for: DebugDeepLinks.hoverNoteNotification)) { note in
                debugForced = matchesDebugQuery(note.object as? String ?? "")
            }
            .onHover { inside in
                hoverTask?.cancel()
                hoverTask = Task {
                    try? await Task.sleep(for: HoverPopoverTiming.delay(entering: inside))
                    guard !Task.isCancelled else { return }
                    guard !inside || anchor.containsMouse else { return }
                    hovering = inside
                    while inside {
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled else { return }
                        if !anchor.containsMouse {
                            hovering = false
                            return
                        }
                    }
                }
            }
            .popover(isPresented: Binding(get: { (hovering || debugForced) && text != nil },
                                          set: { if !$0 { hovering = false; debugForced = false } }),
                     arrowEdge: arrowEdge) {
                Text(text ?? "")
                    .font(.callout)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: 260, alignment: .leading)
            }
            .onDisappear { hoverTask?.cancel() }
    }
}

/// `HoverNote` 的锚点在屏幕上的位置:背景里垫一个空 NSView,要用时按它换算。
@MainActor
private final class HoverAnchor {
    weak var view: NSView?

    var containsMouse: Bool {
        guard let view, let window = view.window else { return false }
        return window.convertToScreen(view.convert(view.bounds, to: nil)).contains(NSEvent.mouseLocation)
    }
}

private struct HoverAnchorView: NSViewRepresentable {
    let anchor: HoverAnchor

    /// 只量位置,不接点击:垫在按钮背后,接了会把点按截走。
    final class PassThroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView {
        let view = PassThroughView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}

extension View {
    /// 悬停一会儿弹一句说明(见 `HoverNote`);text 为 nil 时不弹。气泡默认在下面,`arrowEdge` 换边。
    func hoverNote(_ text: String?, arrowEdge: Edge = .bottom) -> some View {
        modifier(HoverNote(text: text, arrowEdge: arrowEdge))
    }
}
