import AppKit

/// 原始值同 Core `SeasonalEasterEgg.Festival`,也是图片文件名的后半截。
enum Festival: String, CaseIterable {
    case christmas, newyear, springfestival, valentine, halloween, aprilfools, midautumn, worldmusicday
}

extension Stage {
    /// 圆角矩形底下的投影,跟系统给网格图标加的那层接近。
    func bodyShadow() {
        group {
            c.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: rgb(0x000000, 0.30))
            fill(Shape.body(inset: 2), rgb(0xE8C8D8))
        }
    }

    // MARK: 重画的底、音符、横条

    /// 玻璃质感的底:渐变 + 场景 + 原图标那圈双层高光边。
    func glassBody(_ colors: [CGColor], stops: [CGFloat]? = nil, from: CGPoint = pt(160, 40), to: CGPoint = pt(820, 1000),
                   rim: CGFloat = 1, scene: () -> Void = {}) {
        bodyShadow()
        let outer = Shape.body()
        clipped(outer) {
            fill(outer, colors, from: from, to: to, stops: stops)
            scene()
            // 外圈一道浅边、里侧一条亮线、顶上一抹反光。
            ring(-4, 22, from: rgb(0xFFFFFF, 0.20 * rim), to: rgb(0xFFFFFF, 0.20 * rim), y0: 0, y1: 1024)
            ring(22, 27, from: rgb(0xFFFFFF, 0.42 * rim), to: rgb(0xFFFFFF, 0.30 * rim), y0: 0, y1: 1024)
            ring(16, 28, from: rgb(0xFFFFFF, 0.75 * rim), to: rgb(0xFFFFFF, 0), y0: 30, y1: 260)
        }
    }
    /// 外轮廓的一圈环带,从上往下由 from 渐变到 to。
    func ring(_ outer: CGFloat, _ inner: CGFloat, from: CGColor, to: CGColor, y0: CGFloat, y1: CGFloat) {
        group {
            c.addPath(Shape.ring(outer, inner)); c.clip(using: .evenOdd)
            c.drawLinearGradient(gradient([from, to], nil), start: pt(0, y0), end: pt(0, y1), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }
    func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: CGColor) {
        c.drawRadialGradient(gradient([color, color.copy(alpha: 0)!], nil), startCenter: pt(x, y), startRadius: 0, endCenter: pt(x, y), endRadius: r, options: [])
    }

    /// 立体浮起的一块:底色是背光面,正面往上收 lift,跟原图标音符底下那道棱一致。
    func raised(_ p: CGPath, _ colors: [CGColor], edge: CGColor, shadow: CGColor, lift: CGFloat = 13) {
        let b = p.boundingBox
        lifted(shadow, dy: 10, blur: 26, dx: 5) {
            fill(p, edge)
            clipped(p) {
                group {
                    c.translateBy(x: 0, y: -lift)
                    fill(p, colors, from: pt(b.midX, b.minY), to: pt(b.midX, b.maxY))
                }
            }
        }
    }
    func note(_ p: CGPath = Shape.note, _ colors: [CGColor] = [rgb(0xFFFFFF), rgb(0xFFF6FA)], edge: CGColor = rgb(0xCDB6D6), shadow: CGColor) {
        raised(p, colors, edge: edge, shadow: shadow)
    }
    func bars(_ colors: [[CGColor]], shadow: CGColor, glow: CGColor? = rgb(0xFFB020, 0.85)) {
        for i in 0..<3 {
            if i == 0, let glow { lifted(glow, dy: 0, blur: 46) { fill(Shape.bar(0), colors[0][0]) } }
            lifted(shadow, dy: 7, blur: 16, dx: 2) {
                fill(Shape.bar(i), colors[i], from: pt(0, Shape.bars[i].minY), to: pt(0, Shape.bars[i].maxY))
                clipped(Shape.bar(i)) { stroke(Shape.bar(i), rgb(0xFFFFFF, 0.5), 9) }
            }
        }
    }
    static let goldBar = [rgb(0xFFEB6E), rgb(0xFFC02E)]
    static let whiteBar = [rgb(0xFFFFFF), rgb(0xF4EDF6)]

    func snowflake(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ w: CGFloat, _ color: CGColor) {
        for k in 0..<6 {
            group {
                c.translateBy(x: x, y: y); c.rotate(by: CGFloat(k) * .pi / 3)
                stroke(path { $0.move(to: .zero); $0.addLine(to: pt(0, -r))
                    $0.move(to: pt(-r * 0.27, -r * 0.86)); $0.addLine(to: pt(0, -r * 0.56)); $0.addLine(to: pt(r * 0.27, -r * 0.86)) }, color, w)
            }
        }
    }
    func firework(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ w: CGFloat, rays: Int, _ inner: CGColor, _ outer: CGColor) {
        glow(x, y, r * 1.35, outer.copy(alpha: 0.42)!)
        for k in 0..<rays {
            group {
                c.translateBy(x: x, y: y); c.rotate(by: CGFloat(k) * 2 * .pi / CGFloat(rays))
                stroke(path { $0.move(to: pt(0, -r * 0.30)); $0.addLine(to: pt(0, -r * 0.72)) }, inner, w)
                fill(ellipse(0, -r, w * 0.78), outer)
            }
        }
    }
    func cloud(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat, _ colors: [CGColor]) {
        var p: CGPath = rounded(x - 1.5 * s, y - 0.5 * s, 3 * s, s, 0.5 * s)
        for (dx, dy, r) in [(-0.55, -0.45, 0.62), (0.45, -0.72, 0.82), (1.05, -0.2, 0.55)] as [(CGFloat, CGFloat, CGFloat)] {
            p = p.union(ellipse(x + dx * s, y + dy * s, r * s))
        }
        fill(p, colors, from: pt(x, y - 1.5 * s), to: pt(x, y + 0.5 * s))
    }

    // MARK: 各节日

    func draw(_ f: Festival) {
        let body = Shape.body()
        switch f {
        case .christmas:
            let dark = rgb(0x06301F, 0.55)
            glassBody([rgb(0x46B57C), rgb(0x178052), rgb(0x0A4E38)]) {
                glow(800, 260, 420, rgb(0xC9FFD9, 0.35))
                snowflake(812, 238, 116, 25, rgb(0xFFFFFF, 0.95))
                for (x, y, r) in [(170, 330, 26), (248, 500, 17), (120, 560, 15), (940, 590, 18), (690, 330, 15), (170, 150, 17)] as [(CGFloat, CGFloat, CGFloat)] {
                    fill(ellipse(x, y, r), rgb(0xFFFFFF, 0.92))
                }
            }
            bars([Self.goldBar, Self.whiteBar, Self.whiteBar], shadow: dark)
            note(shadow: dark)
            clipped(body) {
                lifted(rgb(0x06301F, 0.35), dy: -4, blur: 20) {
                    fill(path { $0.move(to: pt(0, 838)); $0.addCurve(to: pt(560, 868), control1: pt(170, 760), control2: pt(380, 800))
                        $0.addCurve(to: pt(1024, 812), control1: pt(740, 930), control2: pt(880, 800))
                        $0.addLine(to: pt(1024, 1024)); $0.addLine(to: pt(0, 1024)); $0.closeSubpath() },
                         [rgb(0xFFFFFF), rgb(0xCFE2F2)], from: pt(0, 800), to: pt(0, 1010))
                }
            }
            place(at: pt(432, 222), anchor: pt(0.5, 0.81), width: 440, aspect: 0.86, tilt: 15) { santaHat($0, $1) }

        case .newyear:
            let dark = rgb(0x06051E, 0.6)
            glassBody([rgb(0x4A35B0), rgb(0x27197A), rgb(0x120C44)], rim: 0.8) {
                glow(300, 960, 520, rgb(0xE04FB0, 0.45))
                firework(775, 218, 168, 24, rays: 10, rgb(0xFFF0A0), rgb(0xFFB93A))
                firework(182, 392, 112, 20, rays: 8, rgb(0xFFC4E4), rgb(0xFF6FB5))
                firework(765, 866, 84, 17, rays: 8, rgb(0xFFE0B0), rgb(0xFF8A5C))
            }
            bars([Self.goldBar, Self.whiteBar, Self.whiteBar], shadow: dark)
            note(edge: rgb(0xA99BD8), shadow: dark)
            place(at: pt(412, 226), anchor: pt(0.5, 0.91), width: 300, aspect: 1.2, tilt: 15) { partyHat($0, $1) }

        case .springfestival:
            let dark = rgb(0x5A0208, 0.6)
            glassBody([rgb(0xFF5A3C), rgb(0xDE2323), rgb(0xA80C18)]) {
                glow(770, 200, 330, rgb(0xFFB050, 0.55))
                let g = [rgb(0xFFD873, 0.95), rgb(0xF2A036, 0.95)]
                cloud(850, 968, 125, g); cloud(500, 1030, 105, g); cloud(120, 1040, 115, g)
            }
            bars([Self.goldBar, [rgb(0xFFF3D0), rgb(0xFFE0A0)], [rgb(0xFFF3D0), rgb(0xFFE0A0)]], shadow: dark)
            note(Shape.note, [rgb(0xFFF6CF), rgb(0xFFCF5C)], edge: rgb(0xD98A1E), shadow: dark)
            stroke(path { $0.move(to: pt(772, -10)); $0.addLine(to: pt(772, 40)) }, rgb(0xFFD873), 18)
            place(at: pt(772, 6), anchor: pt(0.5, 0), width: 268, aspect: 1.36) { lantern($0, $1) }

        case .valentine:
            let dark = rgb(0x7A0230, 0.5)
            glassBody([rgb(0xFFA3C4), rgb(0xF55F96), rgb(0xD42C70)]) {
                glow(230, 200, 420, rgb(0xFFE0EC, 0.45))
                fill(Shape.heart(CGRect(x: 800, y: 800, width: 130, height: 120)), rgb(0xFFFFFF, 0.35))
                fill(Shape.heart(CGRect(x: 110, y: 350, width: 110, height: 101)), rgb(0xFFFFFF, 0.38))
            }
            bars([Self.goldBar, Self.whiteBar, Self.whiteBar], shadow: dark)
            // 符头换成一颗心,大小和位置跟原来的符头对齐。
            let head = Shape.heart(CGRect(x: 112, y: 566, width: 318, height: 288))
            note(Shape.stem.union(head), shadow: dark)
            place(at: pt(768, 196), anchor: pt(0.5, 0.5), width: 300, aspect: 0.92, tilt: 12) { heart($0, $1) }

        case .halloween:
            let dark = rgb(0x0E0420, 0.65)
            glassBody([rgb(0x8A48D0), rgb(0x54269A), rgb(0x2C1158)], rim: 0.8) {
                moon(806, 226, 138, glow: 0.5, colors: [rgb(0xFFF2C0), rgb(0xFFC65E), rgb(0xF58A2A)], craters: false)
                glow(275, 720, 330, rgb(0xFF8A2E, 0.45))
            }
            fill(Shape.bat(CGRect(x: 700, y: 160, width: 212, height: 140)), rgb(0x26103F))
            bars([[rgb(0xFFC24A), rgb(0xFF8A1E)], Self.whiteBar, Self.whiteBar], shadow: dark, glow: rgb(0xFF8A1E, 0.8))
            note(Shape.stem, edge: rgb(0xA58CC8), shadow: dark)
            pumpkinHead(shadow: dark)
            place(at: pt(432, 226), anchor: pt(0.5, 0.85), width: 470, aspect: 0.82, tilt: 14) { witchHat($0, $1) }

        case .aprilfools:
            let dark = rgb(0x1C0A48, 0.5)
            glassBody([rgb(0xB07CFF), rgb(0x7A3CE0), rgb(0x5A22B8)]) {
                fill(path { $0.addLines(between: [pt(1024, 0), pt(1024, 1024), pt(0, 1024)]); $0.closeSubpath() },
                     [rgb(0x30D8C8), rgb(0x0A9C9A)], from: pt(700, 400), to: pt(900, 1000))
            }
            // 音符和横条整个倒过来,小丑帽正着戴在翻到上面的符头上。
            group {
                c.translateBy(x: 1024, y: 1024); c.rotate(by: .pi)
                bars([Self.goldBar, Self.whiteBar, Self.whiteBar], shadow: dark)
                note(shadow: dark)
            }
            place(at: pt(738, 212), anchor: pt(0.5, 0.805), width: 440, aspect: 0.80, tilt: 8) { jesterHat($0, $1) }

        case .midautumn:
            let dark = rgb(0x0A0A30, 0.55)
            glassBody([rgb(0x3C4FB4), rgb(0x22307E), rgb(0x141B52)], rim: 0.8) {
                moon(345, 352, 268, glow: 0.5, colors: [rgb(0xFFE9A0), rgb(0xFFCB52), rgb(0xEE9C2C)])
                for (x, y, r) in [(770, 170, 16), (890, 290, 12), (680, 300, 10)] as [(CGFloat, CGFloat, CGFloat)] { fill(ellipse(x, y, r), rgb(0xFFF0B8)) }
                let g = [rgb(0x9FB2F5, 0.9), rgb(0x5E74CF, 0.9)]
                cloud(850, 960, 120, g); cloud(500, 1010, 110, g); cloud(120, 990, 110, g)
            }
            bars([Self.goldBar, Self.whiteBar, Self.whiteBar], shadow: dark)
            note(edge: rgb(0xB9A9C9), shadow: dark)
            place(at: pt(392, 214), anchor: pt(0.5, 0.95), width: 235, aspect: 1.25, tilt: 7) { rabbitEars($0, $1) }

        case .worldmusicday:
            let soft = rgb(0x5A3A78, 0.38)
            glassBody([rgb(0xFFFDF8), rgb(0xFBF1FA), rgb(0xE9E4FA)], rim: 0.5) {
                glow(180, 180, 420, rgb(0xFFD7C8, 0.6)); glow(860, 860, 460, rgb(0xC9D9FF, 0.7))
            }
            bars([Self.goldBar, [rgb(0x5FD08A), rgb(0x34A866)], [rgb(0x5BA8FA), rgb(0x2F7BE0)]], shadow: soft)
            note(Shape.note, [rgb(0xFF9A6A), rgb(0xF25A66)], edge: rgb(0xB82E52), shadow: soft)
            miniNote(742, 236, 0.86, [rgb(0xB48CF5), rgb(0x8A5AE0)], shadow: soft)
            bigHeadphones()
        }
    }

    /// 符头换成杰克南瓜灯,中心和大小跟原来的符头对齐。
    func pumpkinHead(shadow: CGColor) {
        let cx = Shape.headCenter.x, cy = Shape.headCenter.y
        lifted(shadow, dy: 10, blur: 24) {
            stroke(path { $0.move(to: pt(cx, cy - 118)); $0.addQuadCurve(to: pt(cx - 30, cy - 172), control: pt(cx - 2, cy - 152)) }, rgb(0x4C9A3C), 34)
            for (dx, rx) in [(-82, 78), (82, 78), (0, 96)] as [(CGFloat, CGFloat)] {
                radial(ellipse(cx + dx, cy + 4, rx, 130), [rgb(0xFFB04A), rgb(0xF57F1A), rgb(0xCC5208)], center: pt(cx + dx - 10, cy - 40), radius: 165)
            }
        }
        let face = path { p in
            for s in [-1, 1] as [CGFloat] {
                p.addLines(between: [pt(cx + s * 92, cy + 2), pt(cx + s * 26, cy + 2), pt(cx + s * 62, cy - 62)]); p.closeSubpath()
            }
            p.move(to: pt(cx - 104, cy + 32)); p.addQuadCurve(to: pt(cx + 104, cy + 32), control: pt(cx, cy + 66))
            p.addQuadCurve(to: pt(cx - 104, cy + 32), control: pt(cx, cy + 162)); p.closeSubpath()
        }
        fill(face, [rgb(0x3A1204), rgb(0x5C1E04)], from: pt(cx, cy - 60), to: pt(cx, cy + 110))
    }
    func miniNote(_ x: CGFloat, _ y: CGFloat, _ s: CGFloat, _ colors: [CGColor], shadow: CGColor) {
        let p = path { p in
            p.addEllipse(in: CGRect(x: -98, y: 42, width: 84, height: 68)); p.addEllipse(in: CGRect(x: 44, y: 18, width: 84, height: 68))
        }.union(path { $0.addLines(between: [pt(-40, -86), pt(128, -114), pt(128, 54), pt(102, 54), pt(102, -52), pt(-14, -33), pt(-14, 78), pt(-40, 78)]); $0.closeSubpath() })
        group { c.translateBy(x: x, y: y); c.scaleBy(x: s, y: s); raised(p, colors, edge: colors[1], shadow: shadow, lift: 6) }
    }
    /// 整个图标戴一副大耳机:头梁从圆角矩形顶上拱过去,耳罩夹在左右两边、不超出圆角矩形的宽度(跟别的几张一样宽)。
    func bigHeadphones() {
        // 头梁中线:一条上半超椭圆,两端落在耳罩顶上。
        let band = path { p in
            let rx: CGFloat = 460, top: CGFloat = -14, base: CGFloat = 430, e: CGFloat = 3.1
            for i in 0...180 {
                let t = CGFloat.pi * (1 - CGFloat(i) / 180)
                let k = 1 / pow(pow(abs(cos(t)), e) + pow(abs(sin(t)), e), 1 / e)
                let q = pt(512 + rx * k * cos(t), base - (base - top) * k * sin(t))
                if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
            }
        }
        lifted(rgb(0x2A1840, 0.40), dy: 8, blur: 18) {
            // 中灰,不用近黑:深色程序坞上近黑的头梁会融进底色。
            let edge = band.copy(strokingWithWidth: 58, lineCap: .butt, lineJoin: .round, miterLimit: 10)
            fill(edge, [rgb(0x9A9CAE), rgb(0x565868)], from: pt(0, -50), to: pt(0, 400))
            clipped(edge) {
                group { c.translateBy(x: 0, y: -11); stroke(band, rgb(0xFFFFFF, 0.38), 12, cap: .butt) }
            }
            for m in [false, true] {
                fill(rounded(m ? 1018 - 84 : 6, 372, 84, 316, 40), [rgb(0xFF8478), rgb(0xD93C44)], from: pt(0, 372), to: pt(0, 688))
                fill(rounded(m ? 1018 - 102 : 80, 410, 28, 240, 14), rgb(0x2E2A38))
            }
        }
    }
}
