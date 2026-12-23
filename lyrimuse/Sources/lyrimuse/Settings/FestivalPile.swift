import LyrimuseCore
import LyrimuseOrnament
import SwiftUI

// 节日里设置卡片边上的堆积:圣诞积雪、春节红纸屑、中秋桂花、世界音乐日音符落在卡片上沿,元旦金珠、情人节爱心、
// 万圣节蝙蝠、愚人节倒立音符和问号顶在下沿。慢慢堆满,鼠标扫过那一段就抖落、之后补回来。画法、慢钟和视图在模块
// `LyrimuseOrnament`(`FestivalPileKeeper`、`FestivalPileView`、`PileTables`),这里只把它接到卡片上。见 14 章决策 365、第 12 节。

extension View {
    /// 给 `SettingsCard` 的内容垫一层堆积。要挂在 `settingsCardBackground` 之前:挂在玻璃外层会被玻璃盖住,垫在内容后面文字和
    /// 控件也总在它上面。只伸出卡片边外、不改布局;不在节日里、sheet 里的卡没有这一层。
    func festivalPile(cornerRadius: CGFloat, inSheet: Bool) -> some View {
        modifier(FestivalPiled(cornerRadius: cornerRadius, inSheet: inSheet))
    }
}

private struct FestivalPiled: ViewModifier {
    let cornerRadius: CGFloat
    let inSheet: Bool
    @Environment(\.settingsFestival) private var festival

    func body(content: Content) -> some View {
        // 条件写在 background 里面:写在外面的话,跨进、跨出节日时整张卡会换一个身份,展开状态、没提交的输入都会丢。
        content.background(alignment: hangs ? .bottom : .top) {
            if let festival, !inSheet {
                FestivalPileHost(festival: festival, cornerRadius: cornerRadius)
                    .id(festival)
                    .frame(height: PileDrawing.reach + PileDrawing.lip)
                    .offset(y: hangs ? PileDrawing.reach : -PileDrawing.reach)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var hangs: Bool { festival.map { PileStyle.hangs($0) } ?? false }
}

private struct FestivalPileHost: NSViewRepresentable {
    let festival: SeasonalEasterEgg.Festival
    let cornerRadius: CGFloat
    @Environment(\.previewHostVisible) private var windowVisible
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> FestivalPileView {
        FestivalPileView(festival: festival, radius: cornerRadius)
    }

    func updateNSView(_ view: FestivalPileView, context: Context) {
        view.update(reduceMotion: reduceMotion, windowVisible: windowVisible)
    }

    static func dismantleNSView(_ view: FestivalPileView, coordinator: ()) { view.retire() }
}
