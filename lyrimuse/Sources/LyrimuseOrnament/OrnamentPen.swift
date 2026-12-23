import CoreGraphics
import Foundation

func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

/// 全模块的拆字都走这一个,一律出 `String`:换成 `Substring`、切片各处各自展开一套泛型,机器码多出十几 KB。
@inline(never)
func pieces(_ text: String, _ separator: Character) -> [String] { text.split(separator: separator).map { String($0) } }

/// 一行表,从左往右读。读不出来的记一笔 `faults`,不崩;selftest 守着八张表都是 0。
struct OrnamentLine {
    private(set) var tokens: [String]
    private var at = 0
    var faults = 0

    init(_ tokens: [String]) { self.tokens = tokens }

    /// 拆成记号:先按深浅外观挑 `浅|深` 的一边,再把 `$0`、`$1` 换成实参。
    static func split(_ line: String, dark: Bool, args: [String] = []) -> [String] {
        var tokens = pieces(line, " ")
        for (i, token) in tokens.enumerated() {
            var token = token
            if token.contains("|") { token = pieces(token, "|")[dark ? 1 : 0] }
            if token.contains("$") {
                for (k, arg) in args.enumerated() { token = token.replacingOccurrences(of: "$\(k)", with: arg) }
            }
            tokens[i] = token
        }
        return tokens
    }

    var atEnd: Bool { at >= tokens.count }
    var peek: String { atEnd ? "" : tokens[at] }

    mutating func word() -> String {
        guard !atEnd else { faults += 1; return "" }
        at += 1
        return tokens[at - 1]
    }

    /// 还没读的记号。
    var rest: [String] { Array(tokens[at...]) }

    @inline(never)
    mutating func number() -> CGFloat {
        if let value = Double(word()) { return CGFloat(value) }
        faults += 1
        return 0
    }

    /// 接下来连着的数字全读完。
    @inline(never)
    mutating func numbers() -> [CGFloat] {
        var out: [CGFloat] = []
        while !atEnd, let value = Double(tokens[at]) { out.append(CGFloat(value)); at += 1 }
        return out
    }

    /// 把一段路径定义接在当前位置后面。
    mutating func splice(_ more: [String]) { tokens.insert(contentsOf: more, at: at) }
}

/// 照 `OrnamentTables` 里的笔画把一块矩形画成一张 2 倍位图。只碰自己的画布,可以在后台线程跑。
struct OrnamentPen {
    static let scale: CGFloat = 2
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    let context: CGContext
    let book: OrnamentBook
    var faults = 0

    init?(_ rect: CGRect, book: OrnamentBook) {
        let width = Int((rect.width * Self.scale).rounded(.up)), height = Int((rect.height * Self.scale).rounded(.up))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: Self.space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: Self.scale, y: -Self.scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        self.context = context
        self.book = book
    }

    mutating func draw(_ lines: [String], args: [String]) {
        var i = 0
        while i < lines.count {
            var line = OrnamentLine(OrnamentLine.split(lines[i], dark: book.dark, args: args))
            i += 1
            let op = line.word()
            switch op {
            case "*":
                let end = Self.closing(lines, from: i)
                let times = Int(line.number()), turn = line.number() * .pi / 180
                for _ in 0..<times {
                    draw(Array(lines[i..<end]), args: args)
                    context.rotate(by: turn)
                }
                context.rotate(by: -turn * CGFloat(times))
                i = end + 1
            case "{":
                let v = line.numbers()
                context.saveGState()
                guard v.count >= 2 else { line.faults += 1; break }
                context.translateBy(x: v[0], y: v[1])
                if v.count > 2 { context.rotate(by: v[2] * .pi / 180) }
                if v.count > 3 { context.scaleBy(x: v[3], y: v.count > 4 ? v[4] : v[3]) }
            case "}", "]":
                context.restoreGState()
            case "(":
                let dy = line.number(), blur = line.number(), color = colors(&line).colors.first, dx = line.numbers().first ?? 0
                // 投影不跟着坐标系缩放,自己换算成像素。
                let m = context.ctm, unit = sqrt(abs(m.a * m.d - m.b * m.c))
                context.saveGState()
                context.setShadow(offset: CGSize(width: dx * unit, height: -dy * unit), blur: blur * unit, color: color)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            case ")":
                context.endTransparencyLayer()
                context.restoreGState()
            case "[":
                context.saveGState()
                context.addPath(path(&line))
                context.clip()
            case "o":
                let center = point(line.number(), line.number()), radius = line.number()
                if let color = colors(&line).colors.first,
                   let gradient = gradient([color, color.copy(alpha: color.alpha * 0.45)!, color.copy(alpha: 0)!], [0, 0.4, 1]) {
                    context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
                }
            case "f", "s", "v", "h", "g", "r":
                paint(op, &line)
            default:
                if op.hasPrefix("@"), let stroke = book.strokes[String(op.dropFirst())] {
                    draw(stroke, args: line.rest)
                } else {
                    line.faults += 1
                }
            }
            faults += line.faults
        }
    }

    private mutating func paint(_ op: String, _ line: inout OrnamentLine) {
        let frame = line.numbers(), fill = colors(&line), shape = path(&line)
        guard let first = fill.colors.first, !shape.isEmpty else { line.faults += 1; return }
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(shape)
        if op == "f" {
            context.setFillColor(first)
            return context.fillPath()
        }
        if op == "s", let width = frame.first {
            context.setStrokeColor(first)
            context.setLineWidth(width)
            return context.strokePath()
        }
        context.clip()
        let box = shape.boundingBox
        let ends: [CGFloat] = op == "v" ? [0, box.minY, 0, box.maxY] : op == "h" ? [box.minX, 0, box.maxX, 0] : frame
        guard ends.count == (op == "r" ? 3 : 4), let gradient = gradient(fill.colors, fill.stops) else { line.faults += 1; return }
        let start = point(ends[0], ends[1])
        if op == "r" {
            context.drawRadialGradient(gradient, startCenter: start, startRadius: 0, endCenter: start, endRadius: ends[2],
                                       options: .drawsAfterEndLocation)
        } else {
            context.drawLinearGradient(gradient, start: start, end: point(ends[2], ends[3]),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }

    private func gradient(_ colors: [CGColor], _ stops: [CGFloat]?) -> CGGradient? {
        CGGradient(colorsSpace: Self.space, colors: colors as CFArray, locations: stops)
    }

    /// 接下来连着的颜色。没写位置就是均匀分布(`stops` 为 nil)。
    private func colors(_ line: inout OrnamentLine) -> (colors: [CGColor], stops: [CGFloat]?) {
        var colors: [CGColor] = [], stops: [CGFloat] = []
        while line.peek.hasPrefix("#") {
            let parts = pieces(line.word(), "@")
            colors.append(Self.color(parts[0]))
            if parts.count > 1, let stop = Double(parts[1]) { stops.append(stop / 100) }
        }
        return (colors, stops.count == colors.count && !stops.isEmpty ? stops : nil)
    }

    /// `#RRGGBB[:不透明度%]`。
    static func color(_ text: String) -> CGColor {
        let ink = pieces(text, ":"), hex = strtoul(String(ink[0].dropFirst()), nil, 16)
        return CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255,
                       alpha: ink.count > 1 ? (Double(ink[1]) ?? 100) / 100 : 1)
    }

    private func path(_ line: inout OrnamentLine) -> CGPath { book.path(&line) }

    /// 从 `i` 起,跟外面那个 `*` 配对的 `}` 在哪一行。
    private static func closing(_ lines: [String], from i: Int) -> Int {
        var depth = 0
        for k in i..<lines.count {
            if lines[k].hasPrefix("{") || lines[k].hasPrefix("*") { depth += 1 }
            guard lines[k].hasPrefix("}") else { continue }
            if depth == 0 { return k }
            depth -= 1
        }
        return lines.count
    }
}
