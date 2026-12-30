import LyrimuseCore
import SwiftUI

/// 能存进「我的…」的一套预设:悬浮歌词配色主题(`ColorTheme`)、灵动岛预设(`NotchStylePreset`)。
protocol PresetLibraryItem: Identifiable, Equatable where ID == String {
    var id: String { get set }
    var name: String { get set }
}

extension ColorTheme: PresetLibraryItem {}
extension NotchStylePreset: PresetLibraryItem {}

/// 「我的…」那一段各处用的文案,调用点逐条给(各自的 `L10n.t` 字面量)。
struct PresetLibraryTexts {
    /// 段标题(「我的主题」「我的预设」)。
    let title: String
    /// 「自定义」卡的悬停说明。
    let unsavedHelp: String
    /// 「之前的自定义」卡的悬停说明。
    let restorableHelp: String
    /// 新存时输入框的占位文字。
    let namingPlaceholder: String
    /// 改名时输入框的占位文字。
    let renamingPlaceholder: String
    /// 右键菜单「用当前…覆盖」。
    let overwrite: String
    /// 一张卡都没有时的那一行。
    let emptyHint: String
    /// 有自存的卡时最下面那一行。
    let contextHint: String
}

/// 「我的…」那一段:「自定义」卡(当前设置跟哪套都对不上时)、「之前的自定义」卡(套用前手调没存的那套)、自存的卡,
/// 标题行右侧内联的命名 / 改名 / 删除确认。悬浮歌词「主题」和灵动岛「预设」共用这一份,两边的交互不会各改各的。
///
/// 命名、改名与删除确认都摆在标题行右侧,不另起一行:编辑台里这组视图在从舞台上沿往上弹的浮层里,高度封顶在舞台上方的剩余
/// 空间里,多长一行就得滚动才看得见。也不用 `.alert`:宿主之一是 transient 的 `NSPopover`,alert 以 sheet 挂在窗口上,
/// 点进去时承载状态的视图树可能已随浮层销毁。空名禁用「保存」而不是静默丢弃;删除必须二次确认(自存列表的 didSet 立刻落盘、
/// 没有撤销)。存新的、用当前覆盖都只在当前设置对不上任何一套(`isUnsaved`)时做:命名框开着时套了别的预设,框随「自定义」卡
/// 一起收掉,不然存下的是那一套的重复副本。
@MainActor
struct PresetLibrarySection<Item: PresetLibraryItem, Card: View>: View {
    let texts: PresetLibraryTexts
    let columns: [GridItem]
    let rowSpacing: CGFloat
    @Binding var saved: [Item]
    /// 当前设置跟内置、自存的哪一套都对不上:排第一张「自定义」卡,用当前设置画、描选中框,点一下长出命名行。
    let isUnsaved: Bool
    /// 「之前的自定义」:要出就给,不出给 nil(判据在调用方,当前本身没存过时不出)。
    let restorable: Item?
    /// 当前设置打包成一套,名字用给的。
    let snapshot: (String) -> Item
    let isCurrent: (Item) -> Bool
    /// 点自存的卡:先留「之前的自定义」再套用。
    let apply: (Item) -> Void
    /// 点「之前的自定义」:直接套回去。
    let restore: (Item) -> Void
    /// 画一张卡:这一套、是不是当前、右上角标记、悬停说明、点了做什么。
    let card: (Item, Bool, String?, String?, @escaping () -> Void) -> Card

    private enum Editing: Equatable {
        case none
        case naming
        case renaming(String)
        case confirmingDeletion(String)
    }

    @State private var editing: Editing = .none
    @State private var draftName = ""
    @FocusState private var nameFieldFocused: Bool

    private var trimmedName: String {
        draftName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(texts.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    // 设置搜索里「我的主题」「我的预设」各登记成一条,落点是这一行标题。
                    .settingsSearchHighlight(title: texts.title)
                Spacer(minLength: 12)
                editorControls
            }
            .frame(minHeight: 22)
            if isUnsaved || restorable != nil || !saved.isEmpty {
                LazyVGrid(columns: columns, spacing: rowSpacing) {
                    if isUnsaved {
                        card(snapshot(L10n.t("自定义")), true, "square.and.arrow.down", texts.unsavedHelp) {
                            draftName = ""
                            editing = .naming
                        }
                    }
                    if let restorable {
                        card({ var item = restorable; item.name = L10n.t("之前的自定义"); return item }(), false,
                             "arrow.uturn.backward", texts.restorableHelp) {
                            restore(restorable)
                        }
                    }
                    ForEach(saved) { item in
                        card(item, isCurrent(item), nil, nil) { apply(item) }
                            .actionContextMenu { savedItemMenu(item) }
                    }
                }
            } else {
                Text(texts.emptyHint)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            if !saved.isEmpty {
                Text(texts.contextHint)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
        .padding(.vertical, 12)
        .animation(.default, value: editing)
        .animation(.default, value: saved)
        .onChange(of: isUnsaved) { _, unsaved in
            if !unsaved, editing == .naming { editing = .none }
        }
    }

    @ViewBuilder
    private func savedItemMenu(_ item: Item) -> some View {
        Button(L10n.t("重命名…"), systemImage: "pencil") {
            draftName = item.name
            editing = .renaming(item.id)
        }
        Button(texts.overwrite, systemImage: "square.and.arrow.down") { overwrite(item.id) }
            .disabled(!isUnsaved)
        Divider()
        Button(L10n.t("删除"), systemImage: "trash", role: .destructive) { editing = .confirmingDeletion(item.id) }
    }

    /// 标题行右侧的编辑控件:命名 / 改名是输入框 + 保存 + 取消,删除确认是一句提示 + 删除 + 取消。
    @ViewBuilder
    private var editorControls: some View {
        switch editing {
        case .none:
            EmptyView()
        case .naming:
            HStack(spacing: 8) {
                nameField(placeholder: texts.namingPlaceholder) { saveNew() }
                Button(L10n.t("保存")) { saveNew() }
                    .disabled(trimmedName.isEmpty)
                    .fixedSize()
                Button(L10n.t("取消")) { editing = .none }
                    .fixedSize()
            }
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
        case .renaming(let id):
            HStack(spacing: 8) {
                nameField(placeholder: texts.renamingPlaceholder) { rename(id) }
                Button(L10n.t("保存")) { rename(id) }
                    .disabled(trimmedName.isEmpty)
                    .fixedSize()
                Button(L10n.t("取消")) { editing = .none }
                    .fixedSize()
            }
            .settingsGlassButtons()
            .buttonBorderShape(.capsule)
        case .confirmingDeletion(let id):
            if let item = saved.first(where: { $0.id == id }) {
                HStack(spacing: 8) {
                    Text(String(format: L10n.t("删除「%@」？删除后无法恢复"), item.name))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button(L10n.t("删除"), role: .destructive) {
                        saved.removeAll { $0.id == id }
                        editing = .none
                    }
                    .foregroundStyle(.red)
                    .tint(.red)
                    .fixedSize()
                    Button(L10n.t("取消")) { editing = .none }
                        .fixedSize()
                }
                .settingsGlassButtons()
                .buttonBorderShape(.capsule)
            }
        }
    }

    private func nameField(placeholder: String, onSubmit: @escaping () -> Void) -> some View {
        // 文字区 160,跟原生描边框那时一样宽:几种语言的「为当前设置命名」刚好放得下。
        TextField(placeholder, text: $draftName)
            .namedForAccessibility(placeholder)
            .frame(width: 160)
            .focused($nameFieldFocused)
            .settingsGlassTextField(focused: nameFieldFocused)
            .onSubmit(onSubmit)
            .onAppear { nameFieldFocused = true }
    }

    private func saveNew() {
        let name = trimmedName
        guard isUnsaved, !name.isEmpty else { return }
        saved.append(snapshot(name))
        editing = .none
    }

    private func rename(_ id: String) {
        let name = trimmedName
        guard !name.isEmpty, let index = saved.firstIndex(where: { $0.id == id }) else { return }
        saved[index].name = name
        editing = .none
    }

    private func overwrite(_ id: String) {
        guard isUnsaved, let index = saved.firstIndex(where: { $0.id == id }) else { return }
        var updated = snapshot(saved[index].name)
        updated.id = saved[index].id
        saved[index] = updated
    }
}
