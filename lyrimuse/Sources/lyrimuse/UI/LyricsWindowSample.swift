import AppKit
import LyrimuseCore
import SwiftUI

/// 「歌词窗口」预览没放歌时画的示例歌:文字按界面语言取,封面现画。只由 `WindowPlayback(samplesWhenIdle:)` 填进预览
/// 自己那份镜像,别写进 `PlaybackCoordinator` / `LocalPlaybackSource`:那两份连着打卡、缓存、Discord 和别的展示面。
@MainActor
struct LyricsWindowSample {
    let title = L10n.t("歌名")
    let artist = L10n.t("歌手")
    let album = L10n.t("专辑")
    let lines = SampleTrack.lines(
        texts: [L10n.t("这里是上一句歌词示例"), L10n.t("这里是一句歌词示例"), L10n.t("这里是下一句歌词示例"),
                L10n.t("这里是再下一句歌词"), L10n.t("这里是更后面的歌词")],
        romanization: L10n.t("这里是读音示例"), translation: L10n.t("这里是译文示例"))

    /// 封面和由它烘出来的背景,头一次没放歌时打开预览才画。
    static let cover = drawCover()
    static let backgroundLayers = cover.cgImage(forProposedRect: nil, context: nil, hints: nil)
        .flatMap { PlaybackCoordinator.bakeWindowBackgroundLayers(cgImage: $0, seed: 1) }
    static let coverHex: String? = backgroundLayers.map {
        let mean = $0.baked.meanColor
        return String(format: "#%02X%02X%02X", Int(mean.r * 255), Int(mean.g * 255), Int(mean.b * 255))
    }

    private static func drawCover() -> NSImage {
        let side: CGFloat = 480
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSGradient(colors: [NSColor(srgbRed: 0.95, green: 0.55, blue: 0.36, alpha: 1),
                                NSColor(srgbRed: 0.80, green: 0.30, blue: 0.49, alpha: 1),
                                NSColor(srgbRed: 0.36, green: 0.20, blue: 0.48, alpha: 1)])?.draw(in: rect, angle: -45)
            let config = NSImage.SymbolConfiguration(pointSize: side * 0.36, weight: .medium)
                .applying(.init(paletteColors: [NSColor.white.withAlphaComponent(0.9)]))
            if let note = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                note.draw(in: NSRect(x: (side - note.size.width) / 2, y: (side - note.size.height) / 2,
                                     width: note.size.width, height: note.size.height))
            }
            return true
        }
    }
}

private struct LyricsSampleClockKey: EnvironmentKey {
    static let defaultValue: Int? = nil
}

extension EnvironmentValues {
    /// 预览在画示例歌时逐字填色停在哪一毫秒,nil = 照真实播放位置。
    var lyricsSampleClockMs: Int? {
        get { self[LyricsSampleClockKey.self] }
        set { self[LyricsSampleClockKey.self] = newValue }
    }
}

/// 预览此刻画的是不是示例歌,`LyricsWindowPreviewStage` 照它挂「示例歌曲」角标。
struct LyricsWindowPreviewSampleKey: PreferenceKey {
    static var defaultValue: Bool { false }
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
