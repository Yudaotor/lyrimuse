import CoreGraphics
import Foundation

/// 系统自己报的摄像头孔 / 刘海位置(`NSScreen` 上几个没公开的属性),只进诊断包:不进心跳,也不拿它摆灵动岛。
/// 苹果随时可能改掉这些属性,所以 App 侧按名字和返回类型认过才读,这里再核一遍数值,读不到、对不上都写成「没有」。
/// 见 05 章决策 221。
public struct SystemScreenCutout: Equatable, Sendable {
    public enum Reading<Value: Equatable & Sendable>: Equatable, Sendable {
        case value(Value)
        /// 没有,附原因。
        case absent(String)

        func json(_ encode: (Value) -> Any) -> Any {
            switch self {
            case .value(let value): encode(value)
            case .absent(let reason): "没有(\(reason))"
            }
        }
    }

    public static let missing = "系统没有这个属性"
    public static let wrongType = "类型不对"
    static let empty = "系统报的是空"
    static let noHole = "边框路径里没有单独的孔"

    /// `bezelPath` 里单独的孔。坐标是这块屏自己的,左下原点。
    public var bezelHoles: Reading<[CGRect]>
    /// `_centerHUDHardwareFrame`。
    public var centerHUDHardwareFrame: Reading<CGRect>
    /// `_notchFrame`。
    public var notchFrame: Reading<CGRect>
    /// `_restingMenuBarHeight`:菜单栏露着时的高度,自动隐藏时也报。
    public var restingMenuBarHeight: Reading<CGFloat>
    var screenSize: CGSize

    /// 各项传 `.absent` = App 侧就没读到;读到的在这里核数值。
    public init(screenSize: CGSize, bezelPath: Reading<CGPath>, centerHUDHardwareFrame: Reading<CGRect>,
                notchFrame: Reading<CGRect>, restingMenuBarHeight: Reading<CGFloat>) {
        self.screenSize = screenSize
        switch bezelPath {
        case .absent(let reason): bezelHoles = .absent(reason)
        case .value(let path):
            let holes = Self.holes(in: path, screenSize: screenSize)
            bezelHoles = holes.isEmpty ? .absent(Self.noHole) : .value(holes)
        }
        self.centerHUDHardwareFrame = Self.checked(centerHUDHardwareFrame, screenSize: screenSize)
        self.notchFrame = Self.checked(notchFrame, screenSize: screenSize)
        if case .value(let height) = restingMenuBarHeight, !(height > 0 && height <= Self.maxHeight) {
            self.restingMenuBarHeight = .absent("数值不合理 \(height)")
        } else {
            self.restingMenuBarHeight = restingMenuBarHeight
        }
    }

    /// 孔、刘海、菜单栏再高也不会超过这么多点。
    static let maxHeight: CGFloat = 200

    public static func checked(_ reading: Reading<CGRect>, screenSize: CGSize) -> Reading<CGRect> {
        guard case .value(let rect) = reading else { return reading }
        if rect == .zero { return .absent(empty) }
        let numbers = [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height]
        guard numbers.allSatisfy({ $0.isFinite && abs($0) < 100_000 }), rect.size.width > 0, rect.size.width <= screenSize.width,
              rect.size.height > 0, rect.size.height <= maxHeight else {
            return .absent("数值不合理 \(numbers.map { "\($0)" }.joined(separator: ","))")
        }
        return reading
    }

    /// 边框路径按子路径拆开,落在屏幕里、宽高都不到屏幕三分之一的是孔;最外面那圈边框和零散的单点不算。
    public static func holes(in path: CGPath, screenSize: CGSize) -> [CGRect] {
        var pieces: [CGMutablePath] = []
        path.applyWithBlock { element in
            let points = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint:
                let piece = CGMutablePath()
                piece.move(to: points[0])
                pieces.append(piece)
            case .addLineToPoint: pieces.last?.addLine(to: points[0])
            case .addQuadCurveToPoint: pieces.last?.addQuadCurve(to: points[1], control: points[0])
            case .addCurveToPoint: pieces.last?.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .closeSubpath: pieces.last?.closeSubpath()
            @unknown default: break
            }
        }
        let screen = CGRect(origin: .zero, size: screenSize).insetBy(dx: -1, dy: -1)
        return pieces.map(\.boundingBoxOfPath).filter { box in
            [box.origin.x, box.origin.y, box.size.width, box.size.height].allSatisfy(\.isFinite)
                && box.width >= 1 && box.height >= 1 && box.width < screenSize.width / 3 && box.height < screenSize.height / 3
                && screen.contains(box)
        }
    }

    public func json() -> [String: Any] {
        [
            // `top` 是孔上沿离屏幕顶边多远。
            "bezelHoles": bezelHoles.json { holes in
                holes.map { ["x": Double($0.minX), "y": Double($0.minY), "width": Double($0.width), "height": Double($0.height),
                             "top": Double(screenSize.height - $0.maxY)] }
            },
            "centerHUDHardwareFrame": centerHUDHardwareFrame.json { ScreenGeometryReport.json($0) },
            "notchFrame": notchFrame.json { ScreenGeometryReport.json($0) },
            "restingMenuBarHeight": restingMenuBarHeight.json { Double($0) },
        ]
    }
}
