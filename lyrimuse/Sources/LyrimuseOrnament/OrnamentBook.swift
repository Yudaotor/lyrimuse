import CoreGraphics
import Foundation
import LyrimuseCoreBase

/// 一件摆件的表拆开之后:哪些图层、每张位图的笔画、四段动作。拆一次不到 1 毫秒,不画图。
struct OrnamentBook {
    final class Node {
        /// `pose`、`stroke` 不是图层,只在读表时用。
        enum Kind { case sprite, group, stamp, pose, stroke }
        let kind: Kind
        let name: String
        let parent: String
        /// 位图画的那块;x 从正中算起,粒子贴图从左上角算起。
        var rect = CGRect.zero
        var alpha: CGFloat = 1
        var anchor = CGPoint.zero
        /// 裁成圆的分组的半径,0 不裁。
        var radius: CGFloat = 0
        var strokes: [String] = []

        init(_ kind: Kind, _ name: String, in parent: String) { (self.kind, self.name, self.parent) = (kind, name, parent) }
    }

    let dark: Bool
    /// 底座三色和柔光色,表里的 `$0`～`$3`。
    let palette: [String]
    let duration: Double
    private(set) var nodes: [Node] = []
    private(set) var poses: [[String]] = []
    private(set) var strokes: [String: [String]] = [:]
    /// 四段动作:`play`、`encore`、`reduced`、`hover`。
    private(set) var acts: [String: [[String]]] = [:]
    /// 点一下时铭牌上的横条走多久。
    private(set) var singing: CGFloat = 0
    private(set) var faults = 0
    private var shapes: [String: [String]] = [:]

    /// `more`:接在这个节日的表后面读的几行,堆积用它补自己的贴图。
    init(_ festival: SeasonalEasterEgg.Festival, dark: Bool, more: String = "") {
        self.dark = dark
        let (colors, duration) = OrnamentTables.palette(festival)
        palette = pieces(colors, " ")
        self.duration = duration
        read(OrnamentTables.shared)
        read(OrnamentTables.table(festival))
        read(more)
    }

    private mutating func read(_ table: String) {
        var act = ""
        /// 这一行下面的笔画归谁:一个图层(`node`)或一组共用笔画(`stroke`)。
        var node: Node?, stroke: String?
        for text in pieces(table, "\n") {
            // 笔画留着原样:里面的 `$0` 在共用笔画里是实参,画的时候才换。
            let kind = Self.heads[String(text.prefix(1))]
            let words = text.hasPrefix("def ") || kind != nil || !act.isEmpty || ["play", "encore", "reduced", "hover"].contains(pieces(text, " ")[0])
            guard words else {
                if let node { node.strokes.append(text) } else if let stroke { strokes[stroke, default: []].append(text) } else { faults += 1 }
                continue
            }
            var line = OrnamentLine(OrnamentLine.split(text, dark: dark, args: palette))
            let head = line.word(), name = String(head.dropFirst())
            if let kind {
                (node, stroke) = (nil, nil)
                switch kind {
                case .sprite, .group, .stamp:
                    let made = Node(kind, name, in: kind == .stamp ? "" : line.word()), v = line.numbers()
                    guard v.count >= 2 else { faults += 1; continue }
                    if kind == .group {
                        made.anchor = point(v[0], v[1])
                        if v.count > 2 { made.radius = v[2] }
                    } else if kind == .stamp {
                        made.rect = CGRect(x: 0, y: 0, width: v[0], height: v[1])
                    } else {
                        guard v.count == 5 || v.count == 7 else { faults += 1; continue }
                        made.rect = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
                        made.alpha = v[4]
                        made.anchor = v.count == 7 ? point(v[5], v[6]) : point(made.rect.midX, made.rect.midY)
                    }
                    if !line.atEnd { faults += 1 }
                    nodes.append(made)
                    node = made
                case .pose: poses.append([name] + line.rest)
                case .stroke: stroke = name
                }
            } else if head == "def" {
                shapes[line.word()] = line.rest
            } else if line.atEnd || head == "play" {
                act = head
                if head == "play" { singing = line.number() }
            } else {
                acts[act, default: []].append(line.tokens)
            }
            faults += line.faults
        }
    }

    /// 顶格的记号各开一段什么。
    private static let heads: [String: Node.Kind] = ["=": .sprite, ":": .group, "%": .stamp, ".": .pose, ">": .stroke]

    /// 路径记号各吃几个数。
    private static let arity = ["M": 2, "L": 2, "Q": 4, "C": 6, "O": 3, "E": 4, "R": 5, "A": 5, "Y": 3]

    /// 读一段路径,到这一行读完为止。
    func path(_ line: inout OrnamentLine) -> CGPath {
        var done: CGPath?, part = CGMutablePath(), cutting = false, merging = false
        func settle() {
            guard !part.isEmpty else { return }
            done = done.map { cutting ? $0.subtracting(part) : $0.union(part) } ?? part
            part = CGMutablePath()
        }
        while !line.atEnd {
            let op = line.word()
            if let shape = shapes[op] { line.splice(shape); continue }
            if merging, "MOER".contains(op) { settle() }
            if op == "U" || op == "D" {
                settle()
                (merging, cutting) = (true, op == "D")
                continue
            }
            let v = line.numbers()
            if op == "Z" { part.closeSubpath(); continue }
            let need = Self.arity[op] ?? 0
            guard need > 0, !v.isEmpty, v.count % need == 0 else { line.faults += 1; continue }
            for group in 0..<v.count / need {
                let k = group * need
                switch op {
                case "M": part.move(to: point(v[k], v[k + 1]))
                case "L": part.addLine(to: point(v[k], v[k + 1]))
                case "Q": part.addQuadCurve(to: point(v[k + 2], v[k + 3]), control: point(v[k], v[k + 1]))
                case "C": part.addCurve(to: point(v[k + 4], v[k + 5]), control1: point(v[k], v[k + 1]), control2: point(v[k + 2], v[k + 3]))
                case "O", "E":
                    let rx = v[k + 2], ry = need == 4 ? v[k + 3] : rx
                    part.addEllipse(in: CGRect(x: v[k] - rx, y: v[k + 1] - ry, width: 2 * rx, height: 2 * ry))
                case "R":
                    let r = min(v[k + 4], v[k + 2] / 2, v[k + 3] / 2)
                    part.addRoundedRect(in: CGRect(x: v[k], y: v[k + 1], width: v[k + 2], height: v[k + 3]), cornerWidth: r, cornerHeight: r)
                case "A":
                    part.addArc(center: point(v[k], v[k + 1]), radius: v[k + 2], startAngle: v[k + 3], endAngle: v[k + 4], clockwise: false)
                default:
                    for i in 0...40 {
                        let t = CGFloat(i) / 40, angle = .pi * (2.3 * t - 0.95), r = v[k + 2] * (0.7 - 0.52 * t)
                        let p = point(v[k] + r * cos(angle), v[k + 1] + r * sin(angle))
                        if i == 0 { part.move(to: p) } else { part.addLine(to: p) }
                    }
                }
            }
        }
        guard merging, done != nil else { return part }
        settle()
        return done ?? part
    }
}
