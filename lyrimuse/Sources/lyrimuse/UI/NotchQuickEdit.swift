import AppKit
import Combine
import LyrimuseCore
import SwiftUI

// 灵动岛展开卡头部快捷操作的就地编辑:长按或右键那排进入,每颗键左上角一个 ×、格子左边一个「+」,格子之间拖动对调;
// 点卡片上别处、再右键一次、指针离开卡片一会儿退出。手势判定在窗口那一层(`NotchLyricsWindow.sendEvent` →
// `NotchLyricsWindowController.handlePointerButton`),规则在 Core `NotchQuickEdit` / `NotchQuickSlots`,改的是设置编辑区
// 同一份 `AppSettings.notchQuickSlots`。编辑台预览里不进编辑(预览卡不在 `NotchLyricsWindow` 里,窗口找不到它的标记视图)。
// 见 05 章决策 197。

/// 垫在快捷操作那一排(`.row`)、编辑时那颗「+」(`.add`)、顶行音浪命中区(`.wave`)底下的标记视图:灵动岛窗口按下鼠标键时
/// 在自己的视图树里找它,认「按在那排 / 音浪上没有」、「+」列表和声音面板开在哪(`NotchLyricsWindow.quickMarkerRects`)。
/// 不接事件,点击、悬停照旧落到上面的键。
struct NotchQuickEditMarker: NSViewRepresentable {
    enum Kind { case row, add, wave }
    let kind: Kind

    func makeNSView(context: Context) -> MarkerView { MarkerView(kind: kind) }

    func updateNSView(_ view: MarkerView, context: Context) {}

    final class MarkerView: NSView {
        let kind: Kind

        init(kind: Kind) {
            self.kind = kind
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// 编辑模式下的两行格子和「+」。两行都按看得见的格子排开,平时每行只画到最左那颗键再往左几格空格,拖着时空格全画
/// (`NotchQuickSlots.editShownCount`);画不出的键调淡。「+」紧挨两行里画得最多那一行的最左一格,拖着时让到全部格子的最左外侧
/// (`editSpan`)。键底下垫一层淡底,左上角一个 ×;格子之间拖动对调(`DragGesture`,只在这扇窗里拖,不起系统拖放)。不抖;
/// 拖动开始时空格淡入、「+」往左滑开,松手直接收回;「减少动态效果」下都直接跳。见 05 章决策 205。
struct NotchQuickEditGrid: View {
    let controller: any NotchChromeSource
    let slots: NotchQuickSlots
    let visibleSlots: Int
    let tint: Color
    let available: (NotchQuickAction) -> Bool
    @Binding var hovered: QuickActionHint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 正拖着的那一格。用 `@GestureState`:手势被系统取消(不走 `onEnded`)时也自动复位,控制器那边跟着放开离开倒数。
    @GestureState private var drag: Drag?

    private struct Drag: Equatable {
        let from: NotchQuickEdit.Cell
        var translation: CGSize
        var target: NotchQuickEdit.Cell?
    }

    private static let space = "notchQuickEditGrid"
    private static let cell = CGFloat(NotchQuickAction.cellWidth)
    private static let gap = CGFloat(NotchQuickAction.cellSpacing)
    /// 进入编辑时那句说明在气泡登记表里的名字,同整排的锚点。
    static let addKey = "quickEdit.add"

    var body: some View {
        let dragging = drag != nil || controller.quickEditDragging
        let span = slots.editSpan(visibleSlots: visibleSlots, dragging: dragging)
        // 只在拖动开始(变宽)时补间;松手、改格子时直接跳:收窄时补间,滑回来的「+」和淡出的空格会压在已经变宽的文字上。
        let motion: Animation? = reduceMotion || !dragging ? nil : .easeOut(duration: 0.15)
        HStack(alignment: .top, spacing: Self.gap) {
            addButton
            VStack(alignment: .trailing, spacing: NotchExpandedMetrics.trackInfoActionRowSpacing) {
                ForEach(0..<NotchQuickEdit.rowCount, id: \.self) { row in
                    let shown = slots.editShownCount(row, visibleSlots: visibleSlots, dragging: dragging)
                    HStack(spacing: Self.gap) {
                        ForEach(slots.editCells(row, visibleSlots: visibleSlots), id: \.slot) { visible in
                            editCell(NotchQuickEdit.Cell(row: row, slot: visible.slot), action: visible.action,
                                     shown: visible.slot < shown, motion: motion)
                        }
                    }
                    .frame(height: NotchExpandedMetrics.trackInfoActionsHeight)
                    .zIndex(drag?.from.row == row ? 1 : 0)
                }
            }
            .coordinateSpace(.named(Self.space))
            // 格子那一块始终按看得见的格数排、靠右;对外只报画出来的 `span` 格宽,其余空格朝左伸出去(透明、不接指针)。
            // 别改成只排画出来的格子:拖动一开始全显、那一块往左变宽,坐标原点跟着挪,手势的起点还是旧坐标,被拖的键会跳开。
            .fixedSize(horizontal: true, vertical: false)
            .frame(width: CGFloat(NotchQuickEdit.cellsWidth(span)), alignment: .trailing)
        }
        .animation(motion, value: span)
        .onChange(of: drag != nil) { _, dragging in controller.setQuickEditDragging(dragging) }
        .onDisappear { controller.setQuickEditDragging(false) }
    }

    /// 格子左边的「+」:点了开 / 关「+」列表;看得见的格子都满时调淡、点了不开。
    private var addButton: some View {
        let full = slots.firstEmpty(visibleSlots: visibleSlots) == nil
        let label = full ? L10n.t("格子已满") : L10n.t("添加按钮")
        return NotchIconButton(systemName: "plus", glyphSize: 11, hitSize: Self.cell, tint: tint,
                               glyphOpacity: full ? 0.3 : 0.9, restingLevel: controller.quickAddPanelOpen ? 0.24 : 0.12) {
            controller.toggleQuickAddPanel()
        }
        .background(NotchQuickEditMarker(kind: .add))
        // 「+」跟着画出来的格数挪:开着的「+」列表跟过去。报布局算好的位置,别让控制器回头读标记视图:这时它还没挪。
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).midX } action: { controller.quickAddAnchorMoved(midX: $0) }
        .onHover { setHovered($0, key: Self.addKey, text: label) }
        .onReceive(NotchDebugHover.hintKeys) { setHovered($0 == Self.addKey, key: Self.addKey, text: label) }
        .anchorPreference(key: QuickActionAnchorKey.self, value: .bounds) { [Self.addKey: $0] }
        .accessibilityLabel(label)
    }

    private func hintKey(_ cell: NotchQuickEdit.Cell) -> String { "quickEdit.\(cell.text)" }

    /// 指针进出一格(或「+」)。离开时只在记着的还是自己时才清,理由同 `quickActionButton`;空格没有名字(`text` 为 nil),不弹。
    private func setHovered(_ inside: Bool, key: String, text: String?) {
        if inside, let text {
            hovered = QuickActionHint(key: key, text: text)
        } else if hovered?.key == key {
            hovered = nil
        }
    }

    /// `shown` 为假的只会是空格:虚线框不画、不接指针(伸到头部文字上的那几格,点下去算点在别处)。
    private func editCell(_ cell: NotchQuickEdit.Cell, action: NotchQuickAction?, shown: Bool, motion: Animation?) -> some View {
        let dragged = drag?.from == cell
        let targeted = drag?.target == cell && !dragged
        return ZStack(alignment: .topLeading) {
            face(action, targeted: targeted)
                .opacity(shown || action != nil ? 1 : 0)
                .animation(motion, value: shown)
            if let action, !dragged {
                removeBadge(cell, action: action)
            }
        }
        .frame(width: Self.cell, height: Self.cell, alignment: .topLeading)
        .scaleEffect(dragged ? 1.15 : 1)
        .offset(dragged ? drag?.translation ?? .zero : .zero)
        .zIndex(dragged ? 1 : 0)
        .contentShape(Rectangle())
        .gesture(dragGesture(cell), including: action == nil ? .subviews : .all)
        .onHover { setHovered($0, key: hintKey(cell), text: action?.displayName) }
        .onReceive(NotchDebugHover.hintKeys) { setHovered($0 == hintKey(cell), key: hintKey(cell), text: action?.displayName) }
        .anchorPreference(key: QuickActionAnchorKey.self, value: .bounds) { [hintKey(cell): $0] }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(action?.displayName ?? L10n.t("空格子"))
        .allowsHitTesting(shown || action != nil)
        .accessibilityHidden(!shown && action == nil)
    }

    @ViewBuilder
    private func face(_ action: NotchQuickAction?, targeted: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        switch action {
        case nil:
            shape.strokeBorder(tint.opacity(targeted ? 0.7 : 0.25), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .background(shape.fill(tint.opacity(targeted ? 0.14 : 0)))
        case .divider?:
            ZStack {
                shape.fill(tint.opacity(targeted ? 0.3 : 0.08))
                Rectangle().fill(tint.opacity(0.35)).frame(width: 1, height: 12)
            }
        case let action?:
            ZStack {
                shape.fill(tint.opacity(targeted ? 0.3 : 0.14))
                Image(systemName: action.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint.opacity(available(action) ? 0.9 : 0.35))
            }
        }
    }

    /// 左上角的 ×:点了这一格变空格(同设置编辑区的「移除」,后面的键不挪)。
    private func removeBadge(_ cell: NotchQuickEdit.Cell, action: NotchQuickAction) -> some View {
        Button {
            controller.quickEditRemove(cell)
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 11))
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.black, Color.white.opacity(0.9))
                .frame(width: 12, height: 12)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .offset(x: -5, y: -5)
        .accessibilityLabel("\(L10n.t("移除")) \(action.displayName)")
    }

    /// 拖一格到另一格:松手时落在看得见的格子上就对调,落在别处(含左边灰格那一侧)不动。拖动状态只经 `updating` 写,
    /// 别改回 `@State` + `onEnded` 复位:手势被取消时 `onEnded` 不来,格子停在拖着的样子、离开倒数一直不开始。
    private func dragGesture(_ cell: NotchQuickEdit.Cell) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .updating($drag) { value, state, _ in
                state = Drag(from: cell, translation: value.translation, target: target(at: value.location))
            }
            .onEnded { value in
                if let to = target(at: value.location), to != cell { controller.quickEditMove(cell, to: to) }
            }
    }

    private func target(at point: CGPoint) -> NotchQuickEdit.Cell? {
        NotchQuickEdit.slot(at: point, visibleSlots: visibleSlots,
                            rowSpacing: Double(NotchExpandedMetrics.trackInfoActionRowSpacing))
            .map { NotchQuickEdit.Cell(row: $0.row, slot: $0.slot) }
    }
}

/// 「+」点开的列表:一扇无边框面板,贴在卡片下面、横向对着「+」。灵动岛窗口固定尺寸放不下这一列,系统 popover 在
/// `.screenSaver` 层级的非激活面板上位置与层级都不可靠(同 `NotchEditorialPanel`)。分组同设置编辑区的「可添加」
/// (`NotchQuickSlots.addable`:灰格里的键也列出来,选了挪过来),点一颗放进第一个空格并关掉。指针在列表上算没离开卡片。
/// 点灵动岛和列表以外的地方、换歌、灵动岛挪位置或藏起来时关;点灵动岛上的事交给编辑模式自己判(点别处就整个退出编辑)。
@MainActor
final class NotchQuickAddPanel {
    static let shared = NotchQuickAddPanel()

    private static let width: CGFloat = 340
    /// 与卡片下沿的间隙,同简介浮框:指针从卡片移进列表时赶得上收起前那一点点延迟。
    private static let gap: CGFloat = 4

    private var panel: NSPanel?
    private var host: NSHostingView<AnyView>?
    private var ownerWindow: NSWindow?
    private var topEdge: CGFloat = 0
    private var onClose: (() -> Void)?
    private var monitors: [Any] = []
    private var cancellables: Set<AnyCancellable> = []

    private init() {}

    /// 这扇窗(`owner`)开着的列表在屏幕上的矩形;没开着或不是它开的为 nil。
    func frame(ifOwner owner: NSWindow?) -> NSRect? {
        guard let panel, ownerWindow === owner else { return nil }
        return panel.frame
    }

    func close(ifOwner owner: NSWindow?) {
        guard panel != nil, ownerWindow === owner else { return }
        close()
    }

    func close() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        cancellables = []
        panel?.orderOut(nil)
        panel = nil
        host = nil
        ownerWindow = nil
        let closed = onClose
        onClose = nil
        closed?()
    }

    /// `anchorMidX`:「+」在屏幕上的横向中点;`cardBottom`:卡片下沿(屏幕坐标)。
    func show(owner: NSWindow, anchorMidX: CGFloat, cardBottom: CGFloat, visibleSlots: Int,
              onPick: @escaping (NotchQuickAction) -> Void, onHover: @escaping (Bool) -> Void,
              onClose: @escaping () -> Void) {
        close()
        let content = NotchQuickAddList(visibleSlots: visibleSlots, onPick: onPick)
            .padding(12)
            .frame(width: Self.width, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
            .environment(\.colorScheme, .dark)
            .onHover { onHover($0) }
        let hosting = NotchQuickAddHostingView(rootView: AnyView(content))
        hosting.sizingOptions = []
        let panel = ScreenClampedPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = owner.level
        panel.collectionBehavior = owner.collectionBehavior
        // 按设置写,别抄灵动岛那扇窗的 sharingType:运行中读回来的值不可靠(同简介浮框)。
        panel.sharingType = AppSettings.shared.notchHideDuringScreenCapture ? .none : .readWrite
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = hosting
        self.panel = panel
        self.host = hosting
        self.ownerWindow = owner
        self.onClose = onClose
        topEdge = cardBottom - Self.gap
        place(anchorMidX: anchorMidX)
        panel.orderFrontRegardless()

        // 格子变了(这边加了一颗、那边移掉一颗)列表跟着变高变矮,上沿不动。
        AppSettings.shared.$notchQuickSlots.dropFirst().removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.place(anchorMidX: nil) }
            .store(in: &cancellables)
        let p = PlaybackCoordinator.shared
        Publishers.CombineLatest3(p.$title, p.$artist, p.$album)
            .map { "\($0)|\($1)|\($2)" }
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in self?.close() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: owner)
            .sink { [weak self] _ in self?.close() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: owner)
            .sink { [weak self] note in
                guard let win = note.object as? NSWindow, !win.occlusionState.contains(.visible) else { return }
                self?.close()
            }
            .store(in: &cancellables)
        // 列表开着时改了「截屏时隐藏」:跟着改,同简介浮框。
        AppSettings.shared.$notchHideDuringScreenCapture.dropFirst().removeDuplicates()
            .sink { [weak panel] hide in panel?.sharingType = hide ? .none : .readWrite }
            .store(in: &cancellables)
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window !== self.panel, event.window !== self.ownerWindow else { return }
                self.close()
            }
            return event
        }) {
            monitors.append(local)
        }
    }

    /// 「+」挪了(拖动开始全显、松手收回、格子变了):横向重新对着它,上沿不动。不是这扇窗(`owner`)开的不动。
    func follow(anchorMidX: CGFloat, owner: NSWindow?) {
        guard let panel, ownerWindow === owner, abs(panel.frame.midX - anchorMidX) >= 0.5 else { return }
        place(anchorMidX: anchorMidX)
    }

    /// 卡片换了高度(歌词晚到、进出广告):上沿跟着卡片下沿走,横向不动。不是这扇窗(`owner`)开的不动。
    func follow(cardBottom: CGFloat, owner: NSWindow?) {
        guard panel != nil, ownerWindow === owner,
              let next = NotchCardPanelFollow.topEdge(cardBottom: Double(cardBottom), gap: Double(Self.gap),
                                                      current: Double(topEdge)) else { return }
        topEdge = CGFloat(next)
        place(anchorMidX: nil)
    }

    /// 按内容高度摆:上沿贴卡片下沿下面 `gap`,横向对着「+」、夹进那块屏的可用区。`anchorMidX` 为 nil 时横向不动。
    private func place(anchorMidX: CGFloat?) {
        guard let panel, let host else { return }
        let height = max(40, host.fittingSize.height)
        var x = anchorMidX.map { $0 - Self.width / 2 } ?? panel.frame.minX
        if let visible = ownerWindow?.screen?.visibleFrame {
            x = min(max(x, visible.minX + 8), visible.maxX - Self.width - 8)
        }
        panel.setFrame(NSRect(x: x, y: topEdge - height, width: Self.width, height: height), display: true)
    }
}

/// 列表面板的宿主:不激活 App 的面板里第一下点击就要落到键上。
private final class NotchQuickAddHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 「+」列表的内容:标题一行,下面按「可添加」的分组排键(图标 + 名字),点一颗就放进去。
private struct NotchQuickAddList: View {
    @ObservedObject private var settings = AppSettings.shared
    let visibleSlots: Int
    let onPick: (NotchQuickAction) -> Void

    var body: some View {
        let addable = settings.notchQuickSlots.addable(visibleSlots: visibleSlots)
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("添加按钮"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
            ForEach(NotchQuickAction.PaletteGroup.allCases, id: \.self) { group in
                let items = addable.filter { $0.paletteGroup == group }
                if !items.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(NotchQuickAction.paletteGroupTitle(group))
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.45))
                        WrapLayout(horizontalSpacing: 6, verticalSpacing: 6, rowAlignment: .leading) {
                            ForEach(items, id: \.self) { action in
                                NotchQuickAddChip(action: action) { onPick(action) }
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct NotchQuickAddChip: View {
    let action: NotchQuickAction
    let pick: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 4) {
                Image(systemName: action.isDivider ? "minus" : action.symbolName)
                    .font(.system(size: 10, weight: .medium))
                    .rotationEffect(action.isDivider ? .degrees(90) : .zero)
                Text(action.displayName).font(.system(size: 11))
            }
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.white.opacity(hovering ? 0.18 : 0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(action.displayName)
    }
}
