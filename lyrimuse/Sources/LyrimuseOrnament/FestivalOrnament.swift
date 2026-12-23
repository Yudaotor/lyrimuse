import CoreGraphics
import Foundation
import LyrimuseCoreBase
import QuartzCore

/// 设置侧栏底部的节日摆件(14 章第 12 节):一棵图层树,静止时只有位图、没有任何动画;点一下往图层上挂一次性的关键帧动画,
/// 播完自己回到静止。动画全由渲染服务播,别换成逐帧重算。长相和动作在 `OrnamentTables`。
///
/// 单独一个模块、不放进 LyrimuseCore:罗马音小助手也链进整个 Core,放进去安装包里就有两份。
///
/// 位图在后台线程画(`paint`),画好了到主线程搭图层(`init`)。
public final class FestivalOrnament {
    public static let size = CGSize(width: 205, height: 136)
    /// 接点击和悬停的范围(摆件自己的坐标,y 朝下),只圈着摆件本身。
    public static let hotspot = CGRect(x: 48.5, y: 6, width: 108, height: 122)
    /// 一次播放里最多加几把粒子。
    public static let maxEncores = 3

    /// 画好的位图,连同拆好的表。只读,画完交给主线程。
    public struct Art: @unchecked Sendable {
        public let festival: SeasonalEasterEgg.Festival
        public let dark: Bool
        let book: OrnamentBook
        let images: [String: CGImage]
        /// 表里读不出来的地方有几处,正常是 0。
        public let faults: Int
        public var bytes: Int { images.values.reduce(0) { $0 + $1.bytesPerRow * $1.height } }
    }

    /// 画出这件的全部位图。不碰图层,在后台线程调。
    public static func paint(_ festival: SeasonalEasterEgg.Festival, dark: Bool) -> Art {
        let book = OrnamentBook(festival, dark: dark)
        var images: [String: CGImage] = [:], faults = book.faults
        for node in book.nodes where node.kind != .group {
            guard var pen = OrnamentPen(node.rect, book: book) else { faults += 1; continue }
            pen.draw(node.strokes, args: book.palette)
            faults += pen.faults
            images[node.name] = pen.context.makeImage()
        }
        return Art(festival: festival, dark: dark, book: book, images: images, faults: faults)
    }

    public let art: Art
    public let root: CALayer = QuietLayer()
    public private(set) var playing = false
    /// 这一次播放里已经加了几把粒子。
    public private(set) var encores = 0
    /// 这一次什么时候算播完(媒体时间):主段和加的粒子都落完。
    public private(set) var endsAt: CFTimeInterval = 0

    private var layers: [String: CALayer] = [:]
    /// 粒子挂在摆件前面;点击时生出来的图层都记在 `loose`,收尾时一起摘掉。
    private let front = QuietLayer()
    private var loose: [CALayer] = []
    private var start: CFTimeInterval = 0
    /// 悬停抬起来的那些属性此刻的值:点击动画从这里出发、回到这里,播完不闪一下。
    private var raised: [String: CGFloat] = [:]
    private var pointerInside = false
    private var lifted = false
    private var liftMoves = true

    public init(_ art: Art) {
        self.art = art
        root.bounds = CGRect(origin: .zero, size: Self.size)
        let middle = Self.size.width / 2
        for node in art.book.nodes where node.kind != .stamp {
            let layer = QuietLayer()
            let anchor = point(node.anchor.x + middle, node.anchor.y)
            var frame = node.rect.offsetBy(dx: middle, dy: 0)
            if node.kind == .group { frame = root.bounds }
            if node.radius > 0 {
                frame = CGRect(x: anchor.x, y: anchor.y, width: 0, height: 0).insetBy(dx: -node.radius, dy: -node.radius)
                layer.cornerRadius = node.radius
                layer.masksToBounds = true
            }
            layer.bounds = CGRect(origin: .zero, size: frame.size)
            layer.anchorPoint = point((anchor.x - frame.minX) / frame.width, (anchor.y - frame.minY) / frame.height)
            layer.position = anchor
            layer.opacity = Float(node.alpha)
            if let image = art.images[node.name] {
                layer.contents = image
                layer.contentsScale = OrnamentPen.scale
                layer.allowsEdgeAntialiasing = true
            }
            (layers[node.parent] ?? root).addSublayer(layer)
            layers[node.name] = layer
        }
        root.addSublayer(front)
        for pose in art.book.poses {
            var line = OrnamentLine(pose)
            let name = line.word(), prop = line.word()
            layers[name]?.setValue(line.number() * Self.unit(prop), forKeyPath: Self.keyPath(prop))
        }
    }

    // MARK: 悬停、点击、收尾

    /// 指针进出。正在播时先记着,播完再浮起或放下。`reduced`(减弱动态效果)时只透出一点光,不动位置。
    public func pointer(inside: Bool, reduced: Bool) {
        pointerInside = inside
        guard !playing else { return }
        settleHover(reduced: reduced)
    }

    private func settleHover(reduced: Bool) {
        guard pointerInside != lifted else { return }
        lifted = pointerInside
        // 放下时照抬起来那次的办法还原,中途改了系统设置也不会留一截在半空。
        if lifted { liftMoves = !reduced }
        for tokens in art.book.acts["hover"] ?? [] where liftMoves || tokens[1] == "o" {
            var line = OrnamentLine(tokens)
            let name = line.word(), prop = line.word(), path = Self.keyPath(prop)
            guard let layer = layers[name] else { continue }
            let value = lifted ? line.number() * Self.unit(prop) : rest(name, prop)
            raised["\(name).\(path)"] = value
            let ease = CABasicAnimation(keyPath: path)
            ease.fromValue = (layer.presentation() ?? layer).value(forKeyPath: path)
            ease.toValue = value
            ease.duration = 0.22
            ease.timingFunction = CAMediaTimingFunction(name: .easeOut)
            // 按键路径改 `transform.*` 也走图层的 `action(forKey:)`,这里没有隐式动画要关。
            layer.setValue(value, forKeyPath: path)
            layer.add(ease, forKey: "hover-\(path)")
        }
    }

    /// 这个属性静止时的值。
    private func rest(_ name: String, _ prop: String) -> CGFloat {
        if let pose = art.book.poses.first(where: { $0[0] == name && $0[1] == prop }) { return CGFloat(Double(pose[2]) ?? 0) * Self.unit(prop) }
        if prop == "o" { return art.book.nodes.first { $0.name == name }?.alpha ?? 1 }
        return prop.first == "s" ? 1 : 0
    }

    public enum Click: Equatable, Sendable { case played, encored, ignored }

    /// 点一下。正在播时再点只加一把粒子,不重头来;加满 `maxEncores` 次、或者减弱动态效果时不再理。
    @discardableResult
    public func click(at now: CFTimeInterval = CACurrentMediaTime(), reduced: Bool) -> Click {
        if playing {
            guard !reduced, encores < Self.maxEncores else { return .ignored }
            start = now
            encores += 1
            endsAt = max(endsAt, now + 3.2)
            run("encore")
            return .encored
        }
        playing = true
        encores = 0
        start = now
        endsAt = now + art.book.duration
        sing(reduced ? 2.8 : art.book.singing)
        run(reduced ? "reduced" : "play")
        return .played
    }

    /// 收回到静止:摘掉粒子和所有动画。播完时、窗口看不见时、换节日换尺寸时都走这里,播到一半也收得干净。
    public func finish(reduced: Bool) {
        playing = false
        encores = 0
        loose.forEach { $0.removeFromSuperlayer() }
        loose = []
        layers.values.forEach { $0.removeAllAnimations() }
        settleHover(reduced: reduced)
    }

    /// 同 `finish`,连悬停也放下,不带过渡。
    public func reset() {
        pointerInside = false
        finish(reduced: true)
        layers.values.forEach { $0.removeAllAnimations() }
    }

    /// 图层树里此刻有多少图层、多少动画。
    public var census: (layers: Int, animations: Int) {
        func count(_ layer: CALayer) -> (Int, Int) {
            (layer.sublayers ?? []).reduce((1, layer.animationKeys()?.count ?? 0)) { sum, child in
                let more = count(child)
                return (sum.0 + more.0, sum.1 + more.1)
            }
        }
        return count(root)
    }

    /// 正挂着的动画各改哪个属性,有重复。
    public var animatedKeyPaths: [String] {
        var out: [String] = []
        func visit(_ layer: CALayer) {
            for key in layer.animationKeys() ?? [] {
                if let path = (layer.animation(forKey: key) as? CAPropertyAnimation)?.keyPath { out.append(path) }
            }
            layer.sublayers?.forEach(visit)
        }
        visit(root)
        return out
    }

    // MARK: 照表挂动画

    private func run(_ act: String) {
        for tokens in art.book.acts[act] ?? [] {
            var line = OrnamentLine(tokens)
            let head = line.word()
            switch head {
            case "toss": toss(&line)
            case "snow": snow(Int(line.number()), line.number())
            case "bats": bats(Int(line.number()), at: line.number())
            case "move":
                guard let layer = layers[line.word()] else { continue }
                let at = line.number(), length = line.number()
                var shift = CGAffineTransform(translationX: Self.size.width / 2, y: 0)
                move(layer, along: art.book.path(&line).copy(using: &shift), at: at, length, .easeInEaseOut)
            default:
                guard let layer = layers[head] else { continue }
                let prop = line.word(), at = line.number(), length = line.number()
                let ease: CAMediaTimingFunctionName = ["L": .linear, "O": .easeOut][line.word()] ?? .easeInEaseOut
                let values = Self.series(&line).map { $0 * Self.unit(prop) }
                let times = line.atEnd ? nil : Self.series(&line)
                animate(layer, Self.keyPath(prop), values, times, at: at, length, ease, name: head)
            }
        }
    }

    /// 读一串值(或时刻),遇到 `/` 为止。`K`、`B`、`D`、`W`、`T` 的写法见 `OrnamentTables`。
    static func series(_ line: inout OrnamentLine) -> [CGFloat] {
        var out: [CGFloat] = []
        while !line.atEnd {
            out += line.numbers()
            guard !line.atEnd else { break }
            switch line.word() {
            case "/": return out
            case "K":
                let v = (0..<4).map { _ in line.number() }
                out.append(0)
                for i in 0..<Int(v[1]) { out.append(((i + Int(v[3])) % 2 == 0 ? 1 : -1) * v[0] * (1 - v[2] * CGFloat(i) / v[1])) }
                out.append(0)
            case "B":
                let low = line.number(), high = line.number()
                out += (0...Int(line.number())).map { $0 % 2 == 0 ? low : high }
            case "D":
                let swing = line.number(), turns = line.number()
                out += (0...60).map { i in
                    let t = CGFloat(i) / 60
                    return swing * exp(-3.6 * t) * (1 - pow(t, 6)) * sin(2 * .pi * turns * t)
                }
            case "W":
                let v = (0..<5).map { _ in line.number() }
                out += (0...30).map { i in
                    let t = CGFloat(i) / 30
                    return v[0] + v[1] * exp(-v[2] * t) * sin(v[3] * t + v[4])
                }
            case "T":
                let from = line.number(), to = line.number(), steps = line.number()
                out += (0...Int(steps)).map { from + (to - from) * CGFloat($0) / steps }
            default:
                line.faults += 1
            }
        }
        return out
    }

    /// 铭牌上的三条横条像歌词一样一句句往下亮两轮,身后的柔光跟着亮一阵。
    private func sing(_ length: CGFloat) {
        for i in 0..<3 {
            guard let row = layers["row\(i)"] else { continue }
            var values: [CGFloat] = [], times: [CGFloat] = []
            for beat in 0..<6 {
                values += [CGFloat](repeating: beat % 3 == i ? 1 : 0, count: 2)
                times += [CGFloat(beat) / 6 + (beat == 0 ? 0 : 0.1 / length), CGFloat(beat + 1) / 6]
            }
            animate(row, "opacity", values + [i == 1 ? 1 : 0], times + [1], at: 0, length + 0.2, .linear)
        }
        if let halo = layers["halo"] {
            animate(halo, "opacity", [0, 0.9, 0.9, 0], [0, 0.12, 0.7, 1], at: 0, length, .easeInEaseOut, name: "halo")
        }
    }

    private func animate(_ layer: CALayer, _ path: String, _ values: [CGFloat], _ times: [CGFloat]?, at delay: CGFloat, _ length: CGFloat,
                         _ ease: CAMediaTimingFunctionName, name: String = "") {
        guard values.count > 1, times == nil || times?.count == values.count else { return }
        var values = values
        if let held = raised["\(name).\(path)"] {
            if delay < 0.5 { values[0] = held }
            values[values.count - 1] = held
        }
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values
        animation.keyTimes = times?.map { NSNumber(value: Double($0)) }
        animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: ease), count: values.count - 1)
        add(animation, to: layer, at: delay, length, key: path)
    }

    private func move(_ layer: CALayer, along path: CGPath?, at delay: CGFloat, _ length: CGFloat, _ ease: CAMediaTimingFunctionName) {
        let animation = CAKeyframeAnimation(keyPath: "position")
        animation.path = path
        animation.timingFunction = CAMediaTimingFunction(name: ease)
        add(animation, to: layer, at: delay, length, key: "position")
    }

    private func add(_ animation: CAAnimation, to layer: CALayer, at delay: CGFloat, _ length: CGFloat, key: String) {
        animation.duration = CFTimeInterval(length)
        animation.beginTime = start + CFTimeInterval(delay)
        layer.add(animation, forKey: "\(key)-\(delay)")
    }

    // MARK: 粒子(有限个、一次性)

    private func particle(_ name: String, _ size: CGSize, in parent: CALayer) -> CALayer? {
        guard let image = art.images[name] else { return nil }
        let layer = QuietLayer()
        layer.contents = image
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.opacity = 0
        parent.addSublayer(layer)
        loose.append(layer)
        return layer
    }

    /// 第 `i` 颗的第 `k` 个随机量,0～1。各量用互不相干的无理数步长铺开,同一把里不会几颗挤在一处;每次点都一样。
    private func spread(_ i: Int, _ k: Int) -> CGFloat {
        let step = [0.6180340, 0.7548777, 0.5698403, 0.8191725, 0.6710436, 0.5497005, 0.8566749, 0.7244920][k % 8]
        return CGFloat((Double(i + 1) * step + Double(encores) * 0.37 + Double(k) * 0.13).truncatingRemainder(dividingBy: 1))
    }

    /// 抛一把粒子,左右轮着来:带空气阻力,横向越走越慢,竖向趋向匀速。字段依次是:贴图(逗号隔开,轮着用)、几颗、起、分多久抛完、
    /// 出发处的正中 x、离正中多远(两个数一段范围,下同)、出发的 y、横向初速、竖向初速、重力、最多转多快、活多久、阻力、左右摆幅、宽、高
    /// (高写 0 就是正方)。
    private func toss(_ line: inout OrnamentLine) {
        let stamps = pieces(line.word(), ","), v = line.numbers()
        guard !stamps.isEmpty, v.count == 22 else { return }
        for i in 0..<Int(v[0]) {
            func pick(_ k: Int, _ salt: Int) -> CGFloat { v[k] + (v[k + 1] - v[k]) * spread(i, salt) }
            let side: CGFloat = i % 2 == 0 ? -1 : 1, width = pick(18, 6), height = v[21] == 0 ? width : pick(20, 7)
            guard let layer = particle(stamps[i % stamps.count], CGSize(width: width, height: height), in: front) else { continue }
            let from = point(Self.size.width / 2 + v[3] + side * pick(4, 0), pick(6, 1)), speed = point(side * pick(8, 2), pick(10, 3))
            let life = pick(14, 4), drag = v[16], gravity = v[12], delay = v[1] + v[2] * (CGFloat(i) + spread(i, 5)) / v[0]
            var xs: [CGFloat] = [], ys: [CGFloat] = []
            for k in 0...24 {
                let t = CGFloat(k) / 24 * life, gone = (1 - exp(-drag * t)) / drag
                xs.append(from.x + speed.x * gone + v[17] * (sin(t * 3.1 + from.x) - sin(from.x)))
                ys.append(from.y + speed.y * gone + gravity / drag * (t - gone))
            }
            animate(layer, "position.x", xs, nil, at: delay, life, .linear)
            animate(layer, "position.y", ys, nil, at: delay, life, .linear)
            animate(layer, "transform.rotation.z", [0, v[13] * (2 * spread(i, 7) - 1)], nil, at: delay, life, .linear)
            animate(layer, "opacity", [0, 1, 1, 0], [0, 0.06, 0.68, 1], at: delay, life, .easeInEaseOut)
        }
    }

    /// 雪球里的雪:先被甩起来沿球壁打着旋,再各自落回雪地。角度和半径均匀铺开,落点就在转完那一刻的正下方附近,
    /// 半路不往球心收,不会在音符前面挤成一团。
    private func snow(_ count: Int, _ length: CGFloat) {
        guard let globe = layers["inside"] else { return }
        for i in 0..<count {
            let big = i % 6 == 0, size = big ? 6 + 2.5 * spread(i, 6) : 1.7 + 2.1 * spread(i, 6)
            guard let layer = particle(big ? "flake" : "dot", CGSize(width: size, height: size), in: globe) else { continue }
            let radius = 41 * sqrt((CGFloat(i) + 0.5) / CGFloat(count)), angle = 2 * .pi * spread(i, 0)
            let turns = 0.7 + 0.5 * spread(i, 3), life = length * (0.82 + 0.18 * spread(i, 4))
            let landing = 45 + 0.86 * radius * cos(angle + turns * 2 * .pi), ground = 74 + 9 * spread(i, 5), lead = 0.12 + 0.34 * spread(i, 1)
            var xs: [CGFloat] = [], ys: [CGFloat] = []
            for k in 0...28 {
                let t = CGFloat(k) / 28, spun = angle + turns * 2 * .pi * (1 - pow(1 - t, 2.2))
                let m = max(0, (t - lead) / (1 - lead)), fall = m * m * (3 - 2 * m)
                xs.append((45 + radius * cos(spun)) * (1 - fall) + (landing + 3 * sin(t * 9 + angle)) * fall)
                ys.append((43 + radius * 0.92 * sin(spun)) * (1 - fall) + ground * fall)
            }
            animate(layer, "position.x", xs, nil, at: 0.1, life, .linear)
            animate(layer, "position.y", ys, nil, at: 0.1, life, .linear)
            animate(layer, "opacity", [0, 1, 1, 0], [0, 0.05, 0.88, 1], at: 0.1, life, .easeInEaseOut)
        }
    }

    /// 从南瓜的帽子底下一只接一只钻出来,左右散开,扇着翅膀飞远。
    private func bats(_ count: Int, at first: CGFloat) {
        guard let under = layers["under"] else { return }
        let middle = Self.size.width / 2
        for i in 0..<count {
            let width = 13 + 10 * spread(i, 6), side: CGFloat = i % 2 == 0 ? -1 : 1
            guard let layer = particle("bat", CGSize(width: width, height: width * 0.69), in: under) else { continue }
            let length = 1.6 + 0.8 * spread(i, 4), at = first + CGFloat(i) * 0.12
            let end = point(middle + side * (48 + 50 * spread(i, 0)), 6 + 68 * spread(i, 1))
            let path = CGMutablePath()
            path.move(to: point(middle, 46))
            path.addCurve(to: end, control1: point(middle - side * (8 + 26 * spread(i, 2)), 22 * spread(i, 3)),
                          control2: point(middle + side * (20 + 40 * spread(i, 5)), -6 + 66 * spread(i, 7)))
            layer.position = point(middle, 48)
            move(layer, along: path, at: at, length, .easeOut)
            animate(layer, "opacity", [0, 1, 1, 0], [0, 0.08, 0.72, 1], at: at, length, .easeInEaseOut)
            animate(layer, "transform.scale.x", (0...Int(length * 12)).map { $0 % 2 == 0 ? 1 : 0.5 }, nil, at: at, length, .easeInEaseOut)
            animate(layer, "transform.scale.y", [0.4, 1.1], nil, at: at, length, .easeInEaseOut)
        }
    }

    // MARK: 零件

    private static func keyPath(_ prop: String) -> String {
        switch prop {
        case "o": return "opacity"
        case "x", "y": return "transform.translation.\(prop)"
        case "s": return "transform.scale"
        case "sx": return "transform.scale.x"
        case "sy": return "transform.scale.y"
        default: return "transform.rotation.z"
        }
    }

    private static func unit(_ prop: String) -> CGFloat { prop == "rz" ? .pi / 180 : 1 }
}

/// 没有隐式动画的图层:改属性、增删子图层都不自动淡入淡出,只播自己挂的那些。
private final class QuietLayer: CALayer {
    override func action(forKey event: String) -> CAAction? { nil }
}
