import AppKit
import LyrimuseCore
import SwiftUI

/// 设置预览里会动的音浪。胶囊里那份是计时文字(`LiveActivityWave`),系统自己往前走;放进设置窗口里,它每走一格都会让整个窗口
/// 重新排版。这里把同一份字体的一百帧交给 Core Animation 轮着放,App 不参与。
struct LiveActivityPreviewWave: NSViewRepresentable {
    let wave: LiveActivityState.Wave

    func makeNSView(context: Context) -> LiveActivityPreviewWaveView { LiveActivityPreviewWaveView() }
    func updateNSView(_ view: LiveActivityPreviewWaveView, context: Context) { view.show(wave) }
}

final class LiveActivityPreviewWaveView: NSView {
    private var shown: LiveActivityState.Wave?
    private static var cachedFrames: [String: [CGPath]] = [:]

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ wave: LiveActivityState.Wave) {
        guard wave != shown, let host = layer else { return }
        shown = wave
        host.sublayers?.forEach { $0.removeFromSuperlayer() }
        let frames = Self.frames(font: wave.soft == true ? LiveActivityWaveFont.soft : LiveActivityWaveFont.loud)
        let count = wave.movingLayers, now = CACurrentMediaTime()
        for index in 0..<count {
            let bars = CAShapeLayer()
            bars.fillColor = NSColor(LiveActivityWave.color(wave.tint)).cgColor
            bars.opacity = Float(LiveActivityWave.opacities[index])
            bars.path = frames.first
            let steps = CAKeyframeAnimation(keyPath: "path")
            steps.values = frames
            steps.calculationMode = .discrete
            steps.duration = Double(frames.count) / 10
            steps.repeatCount = .infinity
            steps.timeOffset = (now + LiveActivityWave.delay(index, of: count)).truncatingRemainder(dividingBy: steps.duration)
            steps.preferredFrameRateRange = .init(minimum: 10, maximum: 30, preferred: 30)
            bars.add(steps, forKey: "wave")
            host.addSublayer(bars)
        }
    }

    /// 秒的个位加十分位各画一帧,跟计时文字排出来的字形是同一份。
    private static func frames(font name: String) -> [CGPath] {
        if let frames = cachedFrames[name] { return frames }
        let font = CTFontCreateWithName(name as CFString, LiveActivityPillMetrics.waveHeight, nil)
        let frames: [CGPath] = (0..<100).map { step in
            let text = NSAttributedString(string: "0:0\(step / 10).\(step % 10)", attributes: [.font: font])
            let path = CGMutablePath()
            for run in CTLineGetGlyphRuns(CTLineCreateWithAttributedString(text)) as? [CTRun] ?? [] {
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
                CTRunGetGlyphs(run, CFRange(), &glyphs)
                CTRunGetPositions(run, CFRange(), &positions)
                for (glyph, at) in zip(glyphs, positions) {
                    if let shape = CTFontCreatePathForGlyph(font, glyph, nil) { path.addPath(shape, transform: .init(translationX: at.x, y: at.y)) }
                }
            }
            return path
        }
        cachedFrames[name] = frames
        return frames
    }
}
