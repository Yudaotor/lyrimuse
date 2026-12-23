import AppKit

// 配件:灯笼和小丑帽的造型、配色跟 `Settings/FestivalDrawings.swift` 里侧栏用的那两样一致,尺寸、粗细、明暗按程序坞的小尺寸放大加重。
// 每个函数画在自身框 (w, h) 里,由 Stage.place 摆放。

extension Stage {
    func santaHat(_ w: CGFloat, _ h: CGFloat) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(x * w, y * h) }
        lifted {
            let cone = path { c in
                c.move(to: p(0.12, 0.80))
                c.addCurve(to: p(0.50, 0.06), control1: p(0.13, 0.42), control2: p(0.28, 0.08))
                c.addCurve(to: p(0.90, 0.52), control1: p(0.74, 0.04), control2: p(0.90, 0.24))
                c.addCurve(to: p(0.72, 0.42), control1: p(0.84, 0.44), control2: p(0.78, 0.40))
                c.addCurve(to: p(0.88, 0.80), control1: p(0.78, 0.52), control2: p(0.86, 0.66))
                c.closeSubpath()
            }
            fill(cone, [rgb(0xFF5A4E), rgb(0xE3242B), rgb(0xB30F1C)], from: p(0.25, 0.1), to: p(0.75, 0.85))
            let fold = path { c in c.move(to: p(0.72, 0.42)); c.addCurve(to: p(0.56, 0.24), control1: p(0.68, 0.34), control2: p(0.62, 0.27)) }
            stroke(fold, rgb(0x8E0A16, 0.55), 0.028 * w)
            lifted(rgb(0x5A1020, 0.45), dy: 4, blur: 10) {
                fill(rounded(0.02 * w, 0.68 * h, 0.96 * w, 0.26 * h, 0.13 * h), [rgb(0xFFFFFF), rgb(0xE6E9F2)], from: p(0.5, 0.68), to: p(0.5, 0.94))
            }
            lifted(rgb(0x5A1020, 0.40), dy: 3, blur: 8) {
                radial(ellipse(0.88 * w, 0.54 * h, 0.125 * w), [rgb(0xFFFFFF), rgb(0xDDE1EC)], center: p(0.85, 0.49), radius: 0.16 * w)
            }
        }
    }

    func lantern(_ w: CGFloat, _ h: CGFloat) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(x * w, y * h) }
        // 灯身亮金、上下盖深红:底是红的,红灯笼在上面看不出来。
        let caps = [rgb(0xC4161C), rgb(0x8A0810)]
        lifted {
            stroke(path { $0.move(to: p(0.5, 0)); $0.addLine(to: p(0.5, 0.13)) }, rgb(0xD9A03A), 0.07 * w)
            fill(path { $0.addLines(between: [p(0.40, 0.80), p(0.60, 0.80), p(0.68, 1.0), p(0.32, 1.0)]); $0.closeSubpath() },
                 [rgb(0xFFC24A), rgb(0xE08A1E)], from: p(0.5, 0.8), to: p(0.5, 1))
            let body = ellipse(0.5 * w, 0.46 * h, 0.48 * w, 0.31 * h)
            radial(body, [rgb(0xFFF6B8), rgb(0xFFD24A), rgb(0xF29A1E)], center: p(0.42, 0.42), radius: 0.62 * w)
            for r in [0.27, 0.09] as [CGFloat] { stroke(ellipse(0.5 * w, 0.46 * h, r * w, 0.31 * h), rgb(0xC9501A, 0.75), 0.04 * w) }
            fill(rounded(0.24 * w, 0.105 * h, 0.52 * w, 0.10 * h, 0.03 * h), caps, from: p(0.5, 0.1), to: p(0.5, 0.2))
            fill(rounded(0.26 * w, 0.72 * h, 0.48 * w, 0.10 * h, 0.03 * h), caps, from: p(0.5, 0.72), to: p(0.5, 0.82))
        }
    }

    func partyHat(_ w: CGFloat, _ h: CGFloat) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(x * w, y * h) }
        lifted {
            let cone = path { c in
                c.move(to: p(0.06, 0.88)); c.addLine(to: p(0.5, 0.12)); c.addLine(to: p(0.94, 0.88))
                c.addQuadCurve(to: p(0.06, 0.88), control: p(0.5, 1.02)); c.closeSubpath()
            }
            fill(cone, [rgb(0xFFD55A), rgb(0xE8951A)], from: p(0.2, 0.3), to: p(0.8, 0.9))
            clipped(cone) {
                for y in [0.34, 0.58, 0.82] as [CGFloat] {
                    stroke(path { $0.move(to: p(0, y + 0.10)); $0.addLine(to: p(1, y - 0.10)) }, rgb(0xFFFFFF, 0.95), 0.085 * h)
                }
                fill(path { $0.addLines(between: [p(0.5, 0.05), p(1, 0.9), p(0.72, 1.02)]); $0.closeSubpath() }, rgb(0x9A5200, 0.16))
            }
            lifted(rgb(0x5A3000, 0.4), dy: 3, blur: 8) {
                radial(ellipse(0.5 * w, 0.13 * h, 0.16 * w), [rgb(0xFF8FA8), rgb(0xE93B66)], center: p(0.46, 0.09), radius: 0.2 * w)
            }
        }
    }

    func heart(_ w: CGFloat, _ h: CGFloat) {
        let r = CGRect(x: 0, y: 0, width: w, height: h)
        lifted {
            stroke(Shape.heart(r), rgb(0xFFFFFF), 0.11 * w)
            fill(Shape.heart(r), [rgb(0xF5203F), rgb(0xB00024)], from: pt(0.25 * w, 0.1 * h), to: pt(0.7 * w, 0.95 * h))
            group { c.translateBy(x: 0.27 * w, y: 0.25 * h); c.rotate(by: -0.5); fill(ellipse(0, 0, 0.12 * w, 0.075 * w), rgb(0xFFFFFF, 0.65)) }
        }
    }

    func witchHat(_ w: CGFloat, _ h: CGFloat) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(x * w, y * h) }
        let purple = [rgb(0x8E62CC), rgb(0x27114A)]
        lifted {
            let cone = path { c in
                c.move(to: p(0.20, 0.84))
                c.addCurve(to: p(0.48, 0.22), control1: p(0.27, 0.58), control2: p(0.38, 0.36))
                c.addCurve(to: p(0.90, 0.08), control1: p(0.58, 0.08), control2: p(0.78, 0.00))
                c.addCurve(to: p(0.67, 0.32), control1: p(0.79, 0.14), control2: p(0.70, 0.20))
                c.addCurve(to: p(0.80, 0.84), control1: p(0.65, 0.48), control2: p(0.72, 0.66))
                c.closeSubpath()
            }
            fill(cone, purple, from: p(0.3, 0.2), to: p(0.7, 0.85))
            let brim = ellipse(0.5 * w, 0.85 * h, 0.5 * w, 0.125 * h)
            fill(brim, purple, from: p(0.2, 0.74), to: p(0.8, 0.98))
            // 帽带绕着帽身底部,压在帽檐上面,小尺寸也看得到橙色。别加帽扣:小尺寸下跟帽带糊成一团。
            clipped(cone) {
                fill(path { c in
                    c.move(to: p(0, 0.62)); c.addQuadCurve(to: p(1, 0.62), control: p(0.5, 0.68))
                    c.addLine(to: p(1, 0.80)); c.addQuadCurve(to: p(0, 0.80), control: p(0.5, 0.88)); c.closeSubpath()
                }, [rgb(0xFFB03A), rgb(0xF07A14)], from: p(0.2, 0.6), to: p(0.8, 0.85))
            }
        }
    }

    func jesterHat(_ w: CGFloat, _ h: CGFloat) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(x * w, y * h) }
        let gold = [rgb(0xFFE690), rgb(0xD98F1C)]
        lifted {
            fill(path { c in
                c.move(to: p(0.28, 0.80))
                c.addCurve(to: p(0.50, 0.08), control1: p(0.34, 0.44), control2: p(0.40, 0.24))
                c.addCurve(to: p(0.72, 0.80), control1: p(0.60, 0.24), control2: p(0.66, 0.44)); c.closeSubpath()
            }, [rgb(0xFFDC6A), rgb(0xE89A1A)], from: p(0.5, 0.08), to: p(0.5, 0.74))
            for m in [false, true] {
                func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { p(m ? 1 - x : x, y) }
                fill(path { c in
                    c.move(to: q(0.52, 0.80)); c.addCurve(to: q(0.08, 0.58), control1: q(0.46, 0.20), control2: q(0.14, -0.02))
                    c.addCurve(to: q(0.17, 0.80), control1: q(0.17, 0.42), control2: q(0.22, 0.56)); c.closeSubpath()
                }, !m ? [rgb(0x3FE0D2), rgb(0x078A8A)] : [rgb(0xB07CFF), rgb(0x6428C0)], from: q(0.15, 0.1), to: q(0.40, 0.74))
            }
            lifted(rgb(0x3A2000, 0.4), dy: 3, blur: 8) {
                fill(rounded(0.13 * w, 0.72 * h, 0.74 * w, 0.17 * h, 0.085 * h), gold, from: p(0.5, 0.72), to: p(0.5, 0.89))
                for t in [p(0.09, 0.54), p(0.50, 0.10), p(0.91, 0.54)] {
                    radial(ellipse(t.x, t.y, 0.085 * w), [rgb(0xFFF3B8), rgb(0xE8A428)], center: pt(t.x - 0.03 * w, t.y - 0.03 * w), radius: 0.12 * w)
                }
            }
        }
    }

    func moon(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, glow: CGFloat = 0.35, colors: [CGColor] = [rgb(0xFFF8D6), rgb(0xFFDF8A), rgb(0xF3B548)], craters: Bool = true) {
        lifted(rgb(0xFFDC7A, 0.85), dy: 0, blur: r * glow) {
            radial(ellipse(cx, cy, r), colors, center: pt(cx - 0.28 * r, cy - 0.32 * r), radius: 1.5 * r)
            for (x, y, d) in craters ? [(0.24, -0.42, 0.20), (-0.46, 0.18, 0.15), (0.38, 0.42, 0.25)] as [(CGFloat, CGFloat, CGFloat)] : [] {
                fill(ellipse(cx + x * r, cy + y * r, d * r, d * 0.86 * r), rgb(0xD99A34, 0.30))
            }
        }
    }

    func rabbitEars(_ w: CGFloat, _ h: CGFloat) {
        lifted(rgb(0x3A2030, 0.42)) {
            for (cx, tilt) in [(0.30, -15), (0.70, 13)] as [(CGFloat, CGFloat)] {
                group {
                    c.translateBy(x: cx * w, y: 0.95 * h); c.rotate(by: tilt * .pi / 180); c.translateBy(x: -cx * w, y: -0.95 * h)
                    fill(ellipse(cx * w, 0.52 * h, 0.19 * w, 0.5 * h), [rgb(0xFFFFFF), rgb(0xECE9F2)], from: pt(0, 0), to: pt(0, h))
                    fill(ellipse(cx * w, 0.52 * h, 0.095 * w, 0.36 * h), [rgb(0xFFA9BD), rgb(0xF0708F)], from: pt(0, 0.16 * h), to: pt(0, 0.86 * h))
                }
            }
        }
    }
}
