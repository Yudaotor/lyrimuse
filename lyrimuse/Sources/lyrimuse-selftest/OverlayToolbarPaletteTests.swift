import Foundation
import LyrimuseCore

private typealias Palette = OverlayToolbarPalette

/// 播放控制跟随主题:取色规则和接线。由 `runOverlayTests` 调。
@MainActor
func checkToolbarPalette() {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func src(_ rel: String) -> String {
        (try? String(contentsOf: sources.appendingPathComponent(rel), encoding: .utf8)) ?? ""
    }
    func color(_ hex: String) -> (Palette.RGB, Double) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        func c(_ shift: UInt32) -> Double { Double(v >> shift & 0xFF) / 255 }
        return (Palette.RGB(r: c(24), g: c(16), b: c(8)), c(0))
    }
    /// 封面均值按白描边调成文字色,同 `PlaybackCoordinator.artworkAccentColor`。
    func cover(_ hex: String) -> Palette.RGB {
        let c = color(hex).0
        let a = CoverAccentMath.accentAgainstStroke(r: c.r, g: c.g, b: c.b, strokeR: 1, strokeG: 1, strokeB: 1)
        return Palette.RGB(r: a.r, g: a.g, b: a.b)
    }
    func worst(_ p: Palette) -> Double { Palette.worstContrast(p.icon, plate: p.plate, alpha: p.plateAlpha) }

    // 内置主题直接从源码里读,加一套新主题自动进来。
    let theme = src("lyrimuse/Settings/ColorTheme.swift")
    let builtIn = sourceBody("public static var builtInPresets: [ColorTheme]", in: theme) + sourceBody("public static var inkOutline: ColorTheme", in: theme)
    func field(_ name: String, in block: Substring) -> String? {
        block.range(of: name + ": \"").map { String(block[$0.upperBound...].prefix { $0 != "\"" }) }
    }
    var presets: [String: Palette.Theme] = [:]
    for block in builtIn.components(separatedBy: "ColorTheme(").dropFirst().map({ Substring($0) }) {
        guard let id = field("id", in: block), let text = field("foregroundColorHex", in: block),
              let background = field("backgroundColorHex", in: block), let stroke = field("textStrokeColorHex", in: block) else { continue }
        let (bg, bgAlpha) = color(background), (line, lineAlpha) = color(stroke)
        presets[id] = Palette.Theme(text: color(text).0, rainbow: block.contains("rainbow: true"),
                              background: bgAlpha > 0 ? bg : nil, backgroundAlpha: bgAlpha,
                              stroke: block.contains("textStrokeEnabled: true") ? line : nil, strokeAlpha: lineAlpha)
    }
    expectEqual(presets.count, 7, "播放控制配色: 七套写着色值的内置主题都读到了")
    let resolved = presets.mapValues { Palette.resolve($0) }
    expectEqual(resolved.filter { worst($0.value) < 4.5 }.keys.sorted(), [], "播放控制配色: 每套内置主题图标对底板都不低于 4.5")
    expectEqual(resolved.filter { $0.value.plateIsLight }.keys.sorted(),
                ["builtin-frosted-glass", "builtin-ink-outline", "builtin-paper-card"], "播放控制配色: 三套浅底,其余深底")
    for (id, preset) in presets where preset.background != nil {
        expectEqual(resolved[id]?.plate, preset.background, "播放控制配色: \(id) 有背景色,底板就用背景色")
    }
    expectEqual(["builtin-karaoke", "builtin-neon", "builtin-rainbow"].map { resolved[$0]?.plate }, [Palette.darkPlate, Palette.darkPlate, Palette.darkPlate],
                "播放控制配色: 背景透明、描边深的用中性深底,霓虹不拿洋红描边当底")
    expectEqual(["builtin-karaoke", "builtin-rainbow", "builtin-ink-outline"].map { resolved[$0]?.icon },
                [color("#FFD60AFF").0, .white, .black], "播放控制配色: 图标用正文颜色,彩虹用白的")

    let rainbow = Palette.resolve(.init(text: color("#1C1C1EFF").0, rainbow: true, stroke: .white))
    expectEqual([rainbow.icon, rainbow.plate], [.white, Palette.darkPlate], "播放控制配色: 彩虹时备用的文字色和白描边都不算,仍是深底白图标")

    // 跟随封面:白描边,换什么封面底板都是浅的,图标跟着封面色变、够 4.5。
    let covers = ["#F3E7D3FF", "#120D1CFF", "#E3265CFF", "#F6C416FF", "#3F6FB5FF", "#0000FFFF", "#7F7F7FFF"]
    let byCover = covers.map { Palette.resolve(.init(text: cover($0), followsCover: true, stroke: .white)) }
    expectEqual(byCover.map(\.plate), Array(repeating: Palette.lightPlate, count: covers.count), "播放控制配色: 跟随封面时底板按描边选,换歌不变")
    expectEqual(byCover.allSatisfy { worst($0) >= 4.5 }, true, "播放控制配色: 各种封面色都够 4.5")
    expectEqual(Set(byCover.map { "\($0.icon)" }).count, covers.count, "播放控制配色: 图标跟着封面色变")
    let vivid = byCover[2].icon
    expectEqual(vivid.r > vivid.g + 0.3 && vivid.r > vivid.b + 0.3, true, "播放控制配色: 封面色只压深、不变成黑的")
    // 没描边时跟随封面的字一律提亮过,深底;固定色没描边才看文字深浅。
    expectEqual([Palette.resolve(.init(text: .init(r: 0.1, g: 0.1, b: 0.62), followsCover: true)).plate, Palette.resolve(.init(text: .black)).plate,
                 Palette.resolve(.init(text: .white)).plate, Palette.resolve(.init(text: .white, stroke: .white, strokeAlpha: 0.3)).plate],
                [Palette.darkPlate, Palette.lightPlate, Palette.darkPlate, Palette.darkPlate], "播放控制配色: 没描边(或描边很淡)时的底板")
    // 背景色太淡不当底板。
    expectEqual(Palette.resolve(.init(text: .white, background: .init(r: 1, g: 0, b: 0), backgroundAlpha: 0.2)).plate, Palette.darkPlate,
                "播放控制配色: 背景色很淡时看见的主要是桌面,按透明处理")

    // 自定义配色随便配都够 4.5,底板最厚 92%。
    var lowest = 99.0, thickest = 0.0
    let steps = [0.0, 0.25, 0.5, 0.75, 1.0]
    for r in steps { for g in steps { for b in steps { for t in steps { for u in steps {
        let p = Palette.resolve(.init(text: .init(r: t, g: u, b: 1 - t), background: .init(r: r, g: g, b: b), backgroundAlpha: 1))
        lowest = min(lowest, worst(p))
        thickest = max(thickest, p.plateAlpha)
    } } } } }
    expectEqual([lowest >= 4.5, thickest <= 0.92], [true, true], "播放控制配色: 任意文字色和背景色都够 4.5,底板不超过 92%")

    // 红心:哪种底板上都还是红的。
    let hearts = (Array(resolved.values) + byCover).map(\.heart)
    expectEqual(hearts.allSatisfy { $0.r > $0.g + 0.45 && $0.r > $0.b + 0.45 }, true, "播放控制配色: 点亮的「喜欢」仍是红心")
    expectEqual((resolved["builtin-paper-card"]?.heart.luminance ?? 1) < Palette.heartRed.luminance
                    && (resolved["builtin-karaoke"]?.heart.luminance ?? 0) > Palette.heartRed.luminance, true,
                "播放控制配色: 红心在浅底上压暗、深底上提亮")
    let onRed = Palette.resolve(.init(text: .white, background: .init(r: 0.75, g: 0.06, b: 0.12), backgroundAlpha: 0.9))
    expectEqual(onRed.heart.contrast(onRed.plate) >= 3, true, "播放控制配色: 红底板上的红心提亮到看得出来")

    // 开关关着不算、返回 nil,视图走固定的深底白图标。
    var computed = 0
    func once(_ t: Palette.Theme) -> Palette.Theme { computed += 1; return t }
    expectEqual(Palette.resolve(enabled: false, theme: once(.init(text: .white))), nil, "播放控制配色: 关着时没有这套颜色")
    expectEqual(computed, 0, "播放控制配色: 关着时不取颜色")
    expectEqual(Palette.resolve(enabled: true, theme: once(.init(text: .white))), Palette.resolve(.init(text: .white)), "播放控制配色: 开着时按主题算")

    let overlay = src("lyrimuse/UI/LyricsOverlayView.swift")
    let settings = src("lyrimuse/Settings/AppSettings.swift")
    let rows = src("lyrimuse/UI/OverlayStyleSettingsRows.swift")
    expectEqual(sourceHas(settings, "overlayToolbarFollowsTheme = (defaults.object(forKey: Keys.overlayToolbarFollowsTheme) as? Bool) ?? false"), true,
                "播放控制配色接线: 默认关,启动不写回")
    expectEqual([sourceHas(theme, "overlayToolbarFollowsTheme"), sourceHas(rows, "settings.overlayToolbarFollowsTheme = false")], [false, true],
                "播放控制配色接线: 不进配色主题,「恢复默认」带上它")
    expectEqual([sourceHas(overlay, "var toolbarInk: Color { playback.toolbarPalette?.iconColor ?? .white }"),
                 sourceHas(overlay, "Self.toolbarPalettes(p, s).removeDuplicates().sink")], [true, true],
                "播放控制配色接线: 视图只读算好的结果,没有就用白的")
    expectEqual(sourceCount(overlay, "palette: playback.toolbarPalette)"), 3,
                "播放控制配色接线: 控制排、解锁键、「位置已固定」提示一起换")
    let button = sourceBody("private func iconButton(", in: overlay)
    let notice = sourceBody("private func placementLockPill(", in: overlay)
    expectEqual([sourceHas(button, ".fill(toolbarInk.opacity(active ? 0.3 : (hovered ? 0.18 : 0)))"), sourceHas(notice, ".foregroundStyle(toolbarInk)"),
                 sourceHas(button + notice, "white")], [true, true, false], "播放控制配色接线: 悬停和点亮的高亮圆、提示文字也换,没有写死的白")

    checkControlsReveal(stage: src("lyrimuse/UI/OverlayEditorStage.swift"))
    let slot = sourceBody("private var controlsSlot: some View", in: overlay)
    expectEqual([sourceHas(slot, "previewGlassGroup(playbackControls) .opacity(controlsVisible ? 1 : 0)"),
                 sourceHas(slot, "previewGlassGroup(unlockPill) .opacity(unlockPillVisible ? 1 : 0)"),
                 sourceHas(overlay, "if previewLine == nil { pill } else { pill.editorToolbarGlassGroup() }")], [true, true, true],
                "预览露出控制排(接线): 预览里单独一层玻璃容器才有淡入淡出,真窗口不套")
}

/// 拨「播放控制跟随主题」时编辑台预览露出控制排几秒:计时规则和接线。
@MainActor
private func checkControlsReveal(stage: String) {
    var reveal = BriefReveal()
    expectEqual(reveal.isShown, false, "预览露出控制排: 平时不露")
    let first = reveal.begin()
    expectEqual(reveal.isShown, true, "预览露出控制排: 一拨就露")
    let second = reveal.begin()
    reveal.expire(first)
    expectEqual(reveal.isShown, true, "预览露出控制排: 连着拨重新计时,前一次到点不收")
    reveal.expire(second)
    expectEqual(reveal.isShown, false, "预览露出控制排: 最后一次到点收起")
    let left = reveal.begin()
    reveal.cancel()
    expectEqual(reveal.isShown, false, "预览露出控制排: 离开页面立即收起")
    let back = reveal.begin()
    reveal.expire(left)
    expectEqual(reveal.isShown, true, "预览露出控制排: 离开前那次到点,不收回来后新的一次")
    reveal.expire(back)
    expectEqual(reveal.isShown, false, "预览露出控制排: 回来后那次到点照常收")

    let chrome = sourceBody("final class OverlayPreviewChrome", in: stage)
    expectEqual(sourceHas(chrome, "AppSettings.shared.$overlayToolbarFollowsTheme\n            .removeDuplicates()\n            .dropFirst()\n            .sink { [weak self] _ in self?.revealControls() }"),
                true, "预览露出控制排(接线): 只跟这一颗开关,值没变和订阅时的当前值都不算")
    expectEqual(sourceCount(chrome, "revealControls()"), 2, "预览露出控制排(接线): 换主题等别的事不露")
    expectEqual([sourceHas(chrome, "controlsRevealDuration: Duration = .seconds(3)"), sourceHas(chrome, "Task.sleep(for: Self.controlsRevealDuration)"),
                 sourceHas(chrome, "self.controlsReveal.expire(token)")], [true, true, true], "预览露出控制排(接线): 3 秒后凭这一次的凭证收")
    expectEqual([sourceHas(chrome, "let hoveredControl: OverlayControlID? = nil"), sourceHas(chrome, "let isHoveringControlPill = false"),
                 sourceHas(chrome, "func controlsDidBecomeVisible() {}")], [true, true, true], "预览露出控制排(接线): 只看不点,不读播放器")
    expectEqual(sourceHas(stage, ".onDisappear { chrome.hideControls() }"), true, "预览露出控制排(接线): 离开页面收起")
}
