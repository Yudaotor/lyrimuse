import SwiftUI

/// 编辑台工具栏第一行右端那颗「重置 ▾」,五段编辑台(悬浮歌词 / 灵动岛 / 菜单栏 / 触控栏 / 歌词窗口)共用:
/// 跟左边入口同一种玻璃按钮(`editorToolbarButtonStyle`)、同高,点开是一条「恢复默认」加一条不可点的作用范围说明。
/// 范围说明必须在界面上写出来(各编辑台排除的东西不一样,不能只写在动作本体的注释里)。
/// 恢复之后原地换成「撤销」,点一下放回去,什么时候换回「重置」见 `StyleResetUndo`。
struct EditorToolbarResetMenu: View {
    let form: StyleResetForm
    let scope: String
    @ObservedObject private var undo = StyleResetUndo.shared
    @State private var shown = false

    var body: some View {
        let canUndo = undo.canUndo(form)
        Button {
            if canUndo { undo.undo(form) } else { shown.toggle() }
        } label: {
            EditorToolbarResetLabel(showsUndo: canUndo)
        }
        .editorToolbarButtonStyle()
        .fixedSize()
        .accessibilityLabel(canUndo ? L10n.t("撤销") : L10n.t("重置"))
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            SettingsGlassMenuEntries(entries: [.action(L10n.t("恢复默认"), { undo.restoreDefaults(form) }), .divider, .note(scope)]) {
                shown = false
            }
        }
        // 换到别的段、别的页。关掉设置窗口由 `StyleResetUndo` 自己认。
        .onDisappear { undo.forgetAll() }
    }
}

/// 「重置 ▾」和「撤销」叠着排,宽度恒取两者里大的那个:换过去时左边的按钮不跟着挪,第二行的占位也照样同宽。
private struct EditorToolbarResetLabel: View {
    var showsUndo = false

    var body: some View {
        ZStack {
            HStack(spacing: 4) {
                Label(L10n.t("重置"), systemImage: "arrow.uturn.backward")
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .opacity(showsUndo ? 0 : 1)
            Label(L10n.t("撤销"), systemImage: "arrow.uturn.backward")
                .opacity(showsUndo ? 1 : 0)
        }
    }
}

/// 「全部设置」抽屉里「恢复默认」那一行的按钮,跟工具栏那颗同一个动作、同一份撤销。
struct StyleResetRowButton: View {
    let form: StyleResetForm
    @ObservedObject private var undo = StyleResetUndo.shared

    var body: some View {
        Group {
            if undo.canUndo(form) {
                Button(L10n.t("撤销")) { undo.undo(form) }
            } else {
                Button(L10n.t("恢复")) { undo.restoreDefaults(form) }
            }
        }
        .buttonBorderShape(.capsule)
    }
}

/// 菜单栏 / 触控栏编辑台工具栏**第二行末尾的隐藏占位**,宽度跟第一行右端
/// 那颗「重置 ▾」逐像素相同,作用是让两行的按钮逐列对齐。悬浮歌词、歌词窗口第二行比第一行多、对不成列,不放
/// (放了只会把那一行的摘要一起压成「…」,19 章决策 19);灵动岛第二行按内容分宽(`EditorToolbarContentWidthRow`),也不放。
///
/// 为什么这样就能对齐:同一行里的按钮**本来就是等宽的** —— 每颗按钮可伸缩的只有摘要那一截
/// (`.frame(maxWidth: 140)` + `.layoutPriority(-1)`),固定部分(图标 + 标题 + 间隔点)长得一样,
/// 于是余量被平分、一行里三四颗按钮自然一样宽。两行错位的唯一原因是第一行末尾多了「重置 ▾」:
/// 它占掉的那一截让第一行每颗按钮都比第二行窄一点。第二行补一份等宽占位,两行的弹性预算就
/// 一模一样,逐列对齐是这条等分规则自己的结果 —— 不需要 Grid,也不需要量宽度往回喂。
///
/// **必须 `.fixedSize()`**。离屏实测过可压缩的版本(不 `.fixedSize()`):它在有余量时也不肯
/// 占满那一截,两行照旧错位 —— 占位只有"不肯让"才叫占位。
///
/// **别改用 `Grid`**。SwiftUI 的 `Grid` 按**等份**分列、不按内容定宽:离屏实测 600pt 卡片列下
/// 三颗入口的摘要全被压成「…」,右边却还空着一大片,比现在差得多。
///
/// 代价(离屏实测:`ImageRenderer` 复刻三段工具栏,中英 × 499 / 515 / 530 / 600 四档卡片列宽):
/// 第二行的横向预算跟第一行一样少掉「重置 ▾」那一截(中文约 90pt / 英文约 97pt),亏空按既有
/// 规矩先吃摘要。中文全区间标题都不截;英文只有在卡片列 ≤515pt(窗口拖到 minWidth 760 那一档)
/// 时,灵动岛第二行最长的标题会截成「Expand…」—— 那一档的摘要本来就只剩省略号了。再往这两行
/// 加入口或把标题改长之前,按各自 `toolbar` 头注那笔账重新离屏量一遍。
struct EditorToolbarResetReserve: View {
    var body: some View {
        // 占位必须是**同一种玻璃按钮、同一份标签**:拿一个 Label 或定宽矩形来凑会差掉玻璃按钮的内边距。
        Button {} label: { EditorToolbarResetLabel() }
            .editorToolbarButtonStyle()
            .fixedSize()
            .hidden()
            .accessibilityHidden(true)
    }
}
