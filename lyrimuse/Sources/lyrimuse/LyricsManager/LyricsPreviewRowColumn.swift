import LyrimuseCore
import SwiftUI

/// 长内容怎么排:各行的估高和上下左右的留白,跟 `content` 里实际用的同一组数。
struct LyricsPreviewRowPlan {
    let id: LyricsPreviewRowsID
    let spacing: CGFloat
    let horizontalInset: CGFloat
    let topInset: CGFloat
    let bottomInset: CGFloat
    /// 参数是一行的宽。
    let estimates: @MainActor (CGFloat) -> [CGFloat]
}

/// 决定预览各行高度的那几样;变了行的位置就都变,要重新对一次位,长内容从头估。
struct LyricsPreviewRowsID: Equatable {
    let version: Int
    let mode: LyricsManagerDisplayMode
    let showsTimeColumn: Bool
    /// 哪一首(`LyricsManagerPreviewList.resetKey`)、有几行。
    let resetKey: String?
    let rowCount: Int

    /// 同一首、行数也一样(换显示档、换读音):行号说的还是原来那一句,没在跟随时按它留住读到的地方。
    func keepsPlace(from old: Self?) -> Bool {
        old?.resetKey == resetKey && old?.rowCount == rowCount
    }
}

/// 一份预览长内容各行的位置。滚动容器和排行的布局(`LyricsPreviewRowsLayout`)读写同一份:布局把量到的行高记进来,
/// 容器按它定滚动位置和建哪几行。普通歌曲 `stack` 恒为 nil。
final class LyricsPreviewRowBox {
    var stack: LyricsPreviewRowStack?
    /// `stack` 是按这个行宽排的。
    var width: CGFloat = 0
}

/// 长内容此刻建着的行,由滚动容器交给 `LyricsPreviewRowColumn`;环境里是 nil 时整份都建。
struct LyricsPreviewBuiltRows {
    let rows: [Int]
    let box: LyricsPreviewRowBox
    let generation: Int
}

private struct LyricsPreviewBuiltRowsKey: EnvironmentKey {
    static let defaultValue: LyricsPreviewBuiltRows? = nil
}

extension EnvironmentValues {
    var lyricsPreviewBuiltRows: LyricsPreviewBuiltRows? {
        get { self[LyricsPreviewBuiltRowsKey.self] }
        set { self[LyricsPreviewBuiltRowsKey.self] = newValue }
    }
}

/// 预览里从上往下的各行。普通歌曲整份常驻(滚动途中不现建行);长内容只有滚动容器点名的那几行,摆在 `LyricsPreviewRowStack`
/// 给的位置上。
struct LyricsPreviewRowColumn<Row: View>: View {
    let count: Int
    let spacing: CGFloat
    @ViewBuilder let row: (Int) -> Row
    @Environment(\.lyricsPreviewBuiltRows) private var built

    var body: some View {
        if let built {
            LyricsPreviewRowsLayout(box: built.box, generation: built.generation) {
                ForEach(built.rows.filter { $0 < count }, id: \.self) { index in
                    row(index).layoutValue(key: LyricsPreviewRowIndexKey.self, value: index)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: spacing) {
                ForEach(0..<count, id: \.self) { index in row(index) }
            }
        }
    }
}

private struct LyricsPreviewRowIndexKey: LayoutValueKey {
    static let defaultValue = 0
}

/// 长内容的行按 `LyricsPreviewRowStack` 摆:量建着的行、记进去,总高是整份内容的。
private struct LyricsPreviewRowsLayout: Layout {
    let box: LyricsPreviewRowBox
    let generation: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? box.width
        // 只记按 `stack` 那个行宽量的:SwiftUI 会拿别的宽度试排,换宽度时容器也可能还没重估。
        if abs(width - box.width) < 0.5 {
            box.stack?.measure(subviews.map {
                ($0[LyricsPreviewRowIndexKey.self], $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
            })
        }
        guard let stack = box.stack else { return CGSize(width: width, height: 0) }
        return CGSize(width: width, height: stack.contentHeight - stack.top - stack.bottom)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let stack = box.stack else { return }
        for view in subviews {
            let row = view[LyricsPreviewRowIndexKey.self]
            guard stack.tops.indices.contains(row) else { continue }
            view.place(at: CGPoint(x: bounds.minX, y: bounds.minY + stack.tops[row] - stack.top), anchor: .topLeading,
                       proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}
