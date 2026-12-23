import CoreGraphics
import Foundation
import LyrimuseCoreBase

/// 一个节日堆什么:`PileTables` 里那几行读出来的参数,加画好的贴图。一个节日加一种外观做一次,几张卡共用;可以在后台线程做。
public final class PileStyle: @unchecked Sendable {
    /// 堆里的一样东西。
    final class Piece {
        let sprite: CGImage
        /// 飞在半空时的贴图(蝙蝠张着翅膀飞来、收起翅膀挂着)。
        var aloft: CGImage
        let size: CGSize
        let tilt: CGFloat
        let share: Int

        init(_ sprite: CGImage, _ size: CGSize, tilt: CGFloat, share: Int) {
            (self.sprite, aloft, self.size, self.tilt, self.share) = (sprite, sprite, size, tilt, share)
        }
    }

    public let festival: SeasonalEasterEgg.Festival
    public let dark: Bool
    /// true = 顶在卡片下沿,false = 堆在上沿。
    public let hangs: Bool
    /// 表里读不懂的地方有几处。
    public private(set) var faults: Int
    private(set) var kinds: [Piece] = []
    /// 连成一片的雪:多厚,面、底、边线三种颜色;不是雪时是空的。
    private(set) var bank: (depth: CGFloat, colors: [CGColor]) = (0, [])
    /// `PileTables` 里 `heap` 后面那七个数。
    private(set) var heap: [CGFloat] = []

    /// 几张卡共用的那一份。只在 `FestivalPileView.painter` 上碰。
    static var cache: [PileStyle] = []

    static func shared(_ festival: SeasonalEasterEgg.Festival, dark: Bool) -> PileStyle {
        for style in cache where style.festival == festival && style.dark == dark { return style }
        let style = PileStyle(festival, dark: dark)
        cache.append(style)
        return style
    }

    public init(_ festival: SeasonalEasterEgg.Festival, dark: Bool) {
        (self.festival, self.dark) = (festival, dark)
        hangs = Self.hangs(festival)
        let book = OrnamentBook(festival, dark: dark, more: PileTables.stamps)
        faults = book.faults
        var sprites: [String: CGImage] = [:]
        func sprite(_ name: String) -> CGImage? {
            if let done = sprites[name] { return done }
            guard let node = book.nodes.last(where: { $0.kind == .stamp && $0.name == name }),
                  var pen = OrnamentPen(node.rect, book: book) else { return nil }
            pen.draw(node.strokes, args: [])
            faults += pen.faults
            sprites[name] = pen.context.makeImage()
            return sprites[name]
        }
        for text in pieces(PileTables.table(festival), "\n") {
            var line = OrnamentLine(OrnamentLine.split(text, dark: dark))
            let head = line.word()
            if head == "bank" {
                bank = (line.number(), line.rest.map { OrnamentPen.color($0) })
            } else if head == "heap" {
                if (line.word() == "down") != hangs { faults += 1 }
                heap = line.numbers()
            } else if let art = sprite(head) {
                let width = line.number(), tilt = line.number() * .pi / 180
                let piece = Piece(art, CGSize(width: width, height: width * CGFloat(art.height) / CGFloat(art.width)), tilt: tilt, share: Int(line.number()))
                if !line.atEnd { piece.aloft = sprite(line.word()) ?? art }
                kinds.append(piece)
            } else {
                faults += 1
            }
            faults += line.faults
        }
        if kinds.isEmpty || (heap.count == 7) == (bank.colors.count == 3) { faults += 1 }
    }

    /// 往下落的三个节日和世界音乐日堆在上沿,别的粒子往上飘、顶在下沿。
    public static func hangs(_ festival: SeasonalEasterEgg.Festival) -> Bool {
        switch festival {
        case .christmas, .springFestival, .midAutumn, .worldMusicDay: return false
        case .newYear, .valentine, .halloween, .aprilFools: return true
        }
    }
}

/// 画一条堆积要的全部输入,可以在后台线程画。同一个 `seed` 每次画出来的形状一样,只是 `amount` 大了就多一些、先来的不挪位。
public final class PileDrawing: @unchecked Sendable {
    /// 带子伸出卡片外多高。设置页的卡片之间只有 14pt,别超过它。
    public static let reach: CGFloat = 14
    /// 带子压进卡片里的那一截:雪沿往下垂的一点、贴图转斜时的余量。卡片标题行上边距 10pt,碰不到文字。
    public static let lip: CGFloat = 6
    static let column: CGFloat = 2
    static let scale: CGFloat = 2

    let style: PileStyle
    let radius: CGFloat
    let width: CGFloat
    let seed: UInt64
    /// 0 = 还没有,1 = 堆满。
    let amount: CGFloat
    /// 每一列还剩多少(1 = 没碰过),鼠标扫过的地方变小。
    let keep: [CGFloat]

    public init(style: PileStyle, radius: CGFloat, width: CGFloat, seed: UInt64, amount: CGFloat, keep: [CGFloat]? = nil) {
        (self.style, self.radius, self.width, self.seed, self.amount) = (style, radius, width, seed, amount)
        self.keep = keep ?? [CGFloat](repeating: 1, count: Self.columns(width))
    }

    static func columns(_ width: CGFloat) -> Int { Int(width / column) + 2 }

    private struct Dice {
        var s: UInt64
        @inline(never)
        mutating func next() -> CGFloat {
            s &+= 0x9E37_79B9_7F4A_7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return CGFloat((z ^ (z >> 31)) >> 11) / CGFloat(1 << 53)
        }
        mutating func pick(_ low: CGFloat, _ high: CGFloat) -> CGFloat { low + (high - low) * next() }
        /// 一条 0～1 的平滑起伏,每 `step` 点一个随机高度。
        @inline(never)
        mutating func wave(_ count: Int, step: CGFloat) -> [CGFloat] {
            let knots = (0..<Int(CGFloat(count) * PileDrawing.column / step) + 3).map { _ in next() }
            return (0..<count).map { i in
                let p = CGFloat(i) * PileDrawing.column / step, k = Int(p), f = p - CGFloat(k), t = f * f * (3 - 2 * f)
                return knots[k] + (knots[k + 1] - knots[k]) * t
            }
        }
    }

    /// 圆角让边往里退多少:离侧边 `d` 点处,卡片的边比直边低多少。
    private func drop(_ x: CGFloat) -> CGFloat {
        let r = radius * 1.12, d = max(0, min(x, width - x))
        return d >= r ? 0 : r - sqrt(max(0, r * r - (r - d) * (r - d)))
    }

    public func image() -> CGImage? {
        let n = Self.columns(width), height = Self.reach + Self.lip
        guard width > 40, keep.count == n,
              let ctx = CGContext(data: nil, width: Int(width * Self.scale), height: Int(height * Self.scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: OrnamentPen.space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: Self.scale, y: Self.scale)
        // 往下的坐标都是「离边多远」:0 = 卡片的边,正 = 往外。
        ctx.translateBy(x: 0, y: style.hangs ? Self.reach : Self.lip)
        if style.hangs { ctx.scaleBy(x: 1, y: -1) }
        var dice = Dice(s: seed)
        if style.bank.colors.count == 3 { snow(&dice, in: ctx) } else if style.heap.count == 7 { heaps(&dice, in: ctx) }
        return ctx.makeImage()
    }

    // MARK: 连成一片的雪

    private func snow(_ dice: inout Dice, in ctx: CGContext) {
        let n = keep.count, full = style.bank.depth
        let broad = dice.wave(n, step: 52), fine = dice.wave(n, step: 19), late = dice.wave(n, step: 60), hem = dice.wave(n, step: 15)
        var h = [CGFloat](repeating: 0, count: n)
        for i in 0..<n {
            let x = CGFloat(i) * Self.column, end = max(0, min(x, width - x) - radius * 0.42)
            // 两头按平方根收成圆的;有的地方先长、有的后长,开头是断断续续的几片。
            let grown = max(0, min(1, amount * 1.5 - late[i] * 0.5)) * keep[i]
            h[i] = full * min(1, end / (full * 1.6)).squareRoot() * (0.24 + 0.60 * broad[i] + 0.16 * fine[i]) * grown * (0.5 + 0.5 * grown)
        }
        let light = style.bank.colors[0], deep = style.bank.colors[1], rim = style.bank.colors[2]
        /// 从第 `i` 列走到第 `j` 列:相邻列取中点、过中点画二次曲线,折线就圆了。`under` = 走下缘:沿着圆角,微微垂下来一点。
        func trace(_ p: CGMutablePath, _ i: Int, _ j: Int, under: Bool) {
            var last = CGPoint.zero
            for k in stride(from: i, through: j, by: i < j ? 1 : -1) {
                let x = min(CGFloat(k) * Self.column, width)
                let at = CGPoint(x: x, y: (under ? -min(4, h[k] * 0.6) * (0.2 + 0.8 * hem[k]) : h[k]) - drop(x))
                if k != i {
                    p.addQuadCurve(to: CGPoint(x: (last.x + at.x) / 2, y: (last.y + at.y) / 2), control: last)
                } else if p.isEmpty {
                    p.move(to: at)
                } else {
                    p.addLine(to: at)
                }
                last = at
            }
            p.addLine(to: last)
        }
        var i = 0
        while i < n {
            var j = i, thick: CGFloat = 0
            while j < n, h[j] > 0.25 { thick = max(thick, h[j]); j += 1 }
            if j - i > 3 {
                let crest = CGMutablePath(), body = CGMutablePath()
                trace(crest, i, j - 1, under: false)
                trace(body, i, j - 1, under: false)
                trace(body, j - 1, i, under: true)
                body.closeSubpath()
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 4, color: CGColor(srgbRed: 0.20, green: 0.27, blue: 0.42, alpha: 0.42))
                ctx.addPath(body)
                ctx.setFillColor(light)
                ctx.fillPath()
                ctx.restoreGState()
                ctx.saveGState()
                ctx.addPath(body)
                ctx.clip()
                // 从面上往里一层层变深,明暗跟着起伏走;雪越厚过渡越宽。一层就是面上那条线往下挪一截、以上全涂。
                ctx.setFillColor(deep)
                ctx.fill(body.boundingBoxOfPath)
                let sky = CGMutablePath()
                sky.addPath(crest)
                sky.addLine(to: CGPoint(x: crest.currentPoint.x, y: 60))
                sky.addLine(to: CGPoint(x: CGFloat(i) * Self.column, y: 60))
                sky.closeSubpath()
                ctx.setFillColor(light.copy(alpha: 0.24)!)
                for k in 1...10 {
                    var down = CGAffineTransform(translationX: 0, y: -thick * 0.11 * CGFloat(k))
                    if let layer = sky.copy(using: &down) { ctx.addPath(layer) }
                    ctx.fillPath()
                }
                ctx.addPath(crest)
                ctx.setStrokeColor(rim)
                ctx.setLineWidth(min(1.4, thick * 0.35))
                ctx.strokePath()
                ctx.restoreGState()
            }
            i = max(j, i + 1)
        }
    }

    // MARK: 一堆一堆的东西

    /// 每堆一个圆顶,先来的贴着边、后来的往上摞,中间高、两边低;堆和堆之间空着,偶尔散落一两件。
    /// 每件掷几次随机数是固定的,跟画不画它无关:`amount`、`keep` 变了,别的东西不挪位。
    private func heaps(_ dice: inout Dice, in ctx: CGContext) {
        let v = style.heap, margin = radius * 0.7
        var deck: [PileStyle.Piece] = []
        for piece in style.kinds { deck += Array(repeating: piece, count: piece.share) }
        guard !deck.isEmpty else { return }
        /// 放一件:正中在 `x`,上面最多到 `roof`,`level` 是这中间摞到几成高。
        func put(_ x: CGFloat, big: CGFloat, roof: CGFloat, level: CGFloat, order: CGFloat) {
            let piece = deck[Int(dice.next() * CGFloat(deck.count))], tilt = dice.pick(-1, 1) * piece.tilt
            // 躺着的按转过之后的半宽、半高算;比卡片间距还高的缩到放得下。
            let turned = CGSize(width: abs(cos(tilt)) * piece.size.width + abs(sin(tilt)) * piece.size.height,
                                height: abs(cos(tilt)) * piece.size.height + abs(sin(tilt)) * piece.size.width)
            let size = min(big, (Self.reach - 0.8) / turned.height), across = turned.width * size / 2, half = turned.height * size / 2
            let w = piece.size.width * size, h = piece.size.height * size
            guard x - across > margin * 0.6, x + across < width - margin * 0.6,
                  amount * keep[min(keep.count - 1, Int(x / Self.column))] > order else { return }
            let y = half * 0.94 + max(0, min(roof, Self.reach - 0.5) - half * 1.94) * level - drop(x)
            ctx.saveGState()
            ctx.translateBy(x: x, y: y)
            // 顶在下沿的那几种,画布是上下翻过来的,贴图再翻回来。
            if style.hangs { ctx.scaleBy(x: 1, y: -1) }
            ctx.rotate(by: tilt)
            ctx.draw(piece.sprite, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
            ctx.restoreGState()
        }
        var x = margin + dice.pick(-0.3, 0.6) * v[3]
        while x < width - margin {
            let count = Int(dice.pick(v[0], v[1] + 0.99)), spread = CGFloat(count) * v[2] / 2, late = dice.pick(0.05, 0.6), peak = Self.reach * dice.pick(0.7, 1.2)
            let phase = dice.next()
            x += spread
            for k in 0..<count {
                // 按黄金分割挨个铺开,不会几件叠死在一处;开方让中间密、两边疏。
                let side = (phase + CGFloat(k) * 0.618).truncatingRemainder(dividingBy: 1) * 2 - 1, part = CGFloat(k) / CGFloat(count)
                let u = side * (0.24 + 0.76 * abs(side)) + dice.pick(-0.08, 0.08)
                put(x + u * spread, big: 1.1 - v[6] * part + dice.pick(-0.08, 0.08), roof: peak * max(0, 1 - u * u * 1.15),
                    level: 0.5 * part + 0.5 * dice.next(), order: late + part * (0.92 - late))
            }
            let gap = dice.pick(v[3], v[4])
            x += spread
            for _ in 0..<Int(dice.pick(0, v[5] + 0.99)) {
                put(x + dice.next() * max(gap, 30), big: dice.pick(0.75, 1), roof: 0, level: 0, order: dice.pick(0.15, 0.95))
            }
            x += gap
        }
    }
}
