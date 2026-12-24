import SwiftUI

/// GitHub 的标志,单色填充,跟文字用同一种颜色。坐标按 16×16 的画板写。
struct GitHubMark: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 16
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * scale, y: rect.minY + y * scale) }
        var path = Path()
        path.move(to: point(8, 0))
        for curve in Self.curves {
            path.addCurve(to: point(curve[4], curve[5]), control1: point(curve[0], curve[1]), control2: point(curve[2], curve[3]))
        }
        path.closeSubpath()
        return path
    }

    /// 每段一条三次贝塞尔:控制点 1、控制点 2、终点。
    private static let curves: [[CGFloat]] = [
        [3.58, 0, 0, 3.58, 0, 8], [0, 11.54, 2.29, 14.53, 5.47, 15.59],
        [5.87, 15.66, 6.02, 15.42, 6.02, 15.21], [6.02, 15.02, 6.01, 14.39, 6.01, 13.72],
        [4, 14.09, 3.48, 13.23, 3.48, 12.78], [3.39, 12.55, 3, 11.84, 2.66, 11.65],
        [2.38, 11.5, 1.98, 11.13, 2.65, 11.12], [3.28, 11.11, 3.73, 11.7, 3.88, 11.94],
        [4.6, 13.15, 5.75, 12.81, 6.21, 12.6], [6.28, 12.08, 6.49, 11.73, 6.72, 11.53],
        [4.94, 11.33, 3.08, 10.64, 3.08, 7.58], [3.08, 6.71, 3.39, 5.99, 3.9, 5.43],
        [3.82, 5.23, 3.54, 4.41, 3.98, 3.31], [3.98, 3.31, 4.65, 3.1, 6.18, 4.13],
        [6.82, 3.95, 7.5, 3.86, 8.18, 3.86], [8.86, 3.86, 9.54, 3.95, 10.18, 4.13],
        [11.71, 3.09, 12.38, 3.31, 12.38, 3.31], [12.82, 4.41, 12.54, 5.23, 12.46, 5.43],
        [12.97, 5.99, 13.28, 6.7, 13.28, 7.58], [13.28, 10.65, 11.41, 11.33, 9.63, 11.53],
        [9.92, 11.78, 10.17, 12.26, 10.17, 13.01], [10.17, 14.08, 10.16, 14.94, 10.16, 15.21],
        [10.16, 15.42, 10.31, 15.67, 10.71, 15.59], [13.71, 14.53, 16, 11.54, 16, 8],
        [16, 3.58, 12.42, 0, 8, 0],
    ]
}

/// ★ 加仓库的 star 数。数字写全、不缩写成「1.2k」,等宽数字免得刷新时抖一下;取不到时调用方整个不画。
struct GitHubStarCount: View {
    let count: Int
    var starSize: CGFloat = 11
    var numberFont: Font = .system(size: 13, weight: .medium)

    var body: some View {
        HStack(spacing: 4) {
            GitHubStarSymbol(size: starSize)
            Text(verbatim: String(count))
                .font(numberFont)
                .monospacedDigit()
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("GitHub Star 数"))
        .accessibilityValue(String(count))
    }
}

/// 三处点 star 入口用的金色星。
struct GitHubStarSymbol: View {
    let size: CGFloat
    var weight: Font.Weight = .regular
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(systemName: "star.fill")
            .font(.system(size: size, weight: weight))
            .foregroundStyle(colorScheme == .dark ? Color(red: 1, green: 0.82, blue: 0.40) : Color(red: 0.94, green: 0.64, blue: 0.11))
            .accessibilityHidden(true)
    }
}
