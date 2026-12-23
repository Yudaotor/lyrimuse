import AppKit

// 用法见同目录 render.sh。参数:输出目录。每个节日写一张 512 像素的 `FestivalDockIcon-<节日>.png`,另写一张拼图 `board.png` 供人看。
// 先按 1024 画再缩一半:投影的模糊半径按像素算,直接画 512 会糊一倍。

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let side = 512

func context(_ w: Int, _ h: Int) -> CGContext {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    return c
}
func save(_ image: CGImage, _ name: String) {
    try! NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
}

var icons: [CGImage] = []
for festival in Festival.allCases {
    let stage = Stage()
    stage.draw(festival)
    let c = context(side, side)
    c.draw(stage.image, in: CGRect(x: 0, y: 0, width: side, height: side))
    let icon = c.makeImage()!
    // 配件不能被画布裁掉:四条边上的像素必须全透明。
    let rep = NSBitmapImageRep(cgImage: icon)
    let edge = (0..<side).flatMap { [($0, 0), ($0, side - 1), (0, $0), (side - 1, $0)] }
    guard edge.allSatisfy({ rep.colorAt(x: $0.0, y: $0.1)!.alphaComponent < 0.01 }) else {
        print("贴到画布边: \(festival.rawValue)"); exit(1)
    }
    save(icon, "FestivalDockIcon-\(festival.rawValue).png")
    icons.append(icon)
}

// 拼图:浅底、深底各一排,64pt 和 32pt(2x 像素)。
let board = context(1200, 520)
for (row, background) in [rgb(0xCBD8E8), rgb(0x1B2030)].enumerated() {
    let top = CGFloat(520 - row * 260)
    board.setFillColor(background); board.fill(CGRect(x: 0, y: top - 260, width: 1200, height: 260))
    for (i, icon) in icons.enumerated() {
        board.draw(icon, in: CGRect(x: 24 + CGFloat(i) * 146, y: top - 150, width: 128, height: 128))
        board.draw(icon, in: CGRect(x: 56 + CGFloat(i) * 146, y: top - 236, width: 64, height: 64))
    }
}
save(board.makeImage()!, "board.png")
