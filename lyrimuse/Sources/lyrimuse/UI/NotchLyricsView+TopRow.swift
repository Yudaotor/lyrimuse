import AppKit
import SwiftUI
import Combine
import LyrimuseCore
import os

// 灵动岛卡片主视图(`NotchLyricsView`,主体在 NotchLyricsView.swift)的顶行:刘海空当与品牌胶囊、音浪、两只耳朵里的可配模块。
extension NotchLyricsView {
    /// 无刘海屏可用中间区域放常驻控制，其余布局保留顶行歌词或物理刘海所需宽度。
    @ViewBuilder private var notchGap: some View {
        if controller.cardLayout.showsCenteredControls {
            centeredPlaybackControls
        } else {
            Spacer(minLength: 0).frame(width: controller.cardLayout.topRowGap)
        }
    }

    private var centeredPlaybackControls: some View {
        let side = NotchIslandSizing.buttonSide
        let state = controller.isAdBreakNow ? nil : playback.isFavorited
        let label = controller.isAdBreakNow ? L10n.t("广告中") : (state == true ? L10n.t("取消喜欢") : L10n.t("喜欢"))
        return HStack(spacing: NotchIslandSizing.buttonSpacing) {
            controlButton("backward.fill", glyphSize: 13, hitSize: side, command: .previous) {
                MusicPlaybackController.previousTrack()
            }
            controlButton(playback.isPlayingNow ? "pause.fill" : "play.fill", glyphSize: 16, hitSize: side) {
                PlaybackCoordinator.shared.userTogglePlayPause()
            }
            controlButton("forward.fill", glyphSize: 13, hitSize: side, command: .next) {
                MusicPlaybackController.nextTrack()
            }
            // 未取得播放器状态时仍可点按补授权。只有明确读到 false 才画空心。
            NotchIconButton(systemName: state.map { $0 ? "heart.fill" : "heart" } ?? "heart.slash", glyphSize: 14, hitSize: side,
                            tint: accentOrWhite, glyphOpacity: state == nil ? 0.7 : 1) {
                PlaybackCoordinator.shared.toggleIslandFavorite()
            }
            .disabled(controller.isAdBreakNow)
            .accessibilityLabel(Text(label))
            .help(state == nil && !controller.isAdBreakNow ? label + " · " + L10n.t("重试") : label)
        }
        .frame(width: NotchIslandSizing.controlsWidth)
    }

    /// 两只耳朵之间那一段当前句(「歌词放在」选「中间」)。定宽、以卡片中心为锚、常驻只切透明度,
    /// 同 `cardBodyLayer` 里的各块:展开 / 收起时原地淡出,不跟着耳朵平移。有刘海时一句跨过刘海(`acrossNotchLyrics`),
    /// 岛屏上跨过系统灵动岛(`acrossIslandLyrics`)。
    var topRowLyrics: some View {
        Group {
            if controller.island.isIsland {
                acrossIslandLyrics
            } else if controller.notchWidth > 0 {
                acrossNotchLyrics
            } else {
                singleLyricLine()
                    .frame(width: controller.topRowLyricsWidth, height: controller.contentTopInset)
            }
        }
        .modifier(NotchCardLayerActive(active: controller.showsTopRowLyrics))
    }

    /// 有刘海时的「中间」:刘海左右两段连成一条文字带(`NotchTopRowAcrossNotch`)。同一句画两份、读同一个播放时钟,
    /// 左段露出带上 `[0, leftEnd)`(西文词整个挪到右段时左段末尾空一截)、右段从 `leftEnd` 接着露出,填色、滚动、换句在两段
    /// 之间是连着的;刘海那一截空着。两份各自裁到自己那一段,左段裁到 `leftEnd`、右段贴着刘海边裁,朝外那一边和上下多留出
    /// 阴影的位置。见 05 章决策 174、175。
    private var acrossNotchLyrics: some View {
        let band = controller.topRowLyricsWidth
        let segments = NotchTopRowAcrossNotch.segments(lyricWidth: band)
        let frame = topRowLineFrame(bandWidth: band, split: segments.left)
        let height = controller.contentTopInset
        func segment(width: CGFloat, shift: CGFloat, leading: CGFloat, trailing: CGFloat) -> some View {
            singleLyricLine()
                .frame(width: frame.width, height: height)
                .offset(x: shift)
                .frame(width: width, height: height, alignment: .leading)
                .clipShape(NotchSegmentClip(leading: leading, trailing: trailing, vertical: Self.segmentBleed))
        }
        return HStack(spacing: 0) {
            segment(width: segments.left, shift: frame.x, leading: Self.segmentBleed,
                    trailing: min(0, frame.leftEnd - segments.left))
            Color.clear.frame(width: controller.notchWidth)
            segment(width: segments.right, shift: frame.x - frame.leftEnd, leading: 0, trailing: Self.segmentBleed)
                .accessibilityHidden(true)
        }
    }

    /// 岛屏上的「中间」:画法同 `acrossNotchLyrics`(同一句两份、同一个播放时钟、各自裁到自己那一段),空当换成让给系统灵动岛的那段,
    /// 断在哪、怎么居中、从右往左怎么摆按 `NotchTopRowAcrossNotch.islandFrame`。跟唱滚动时正在唱的字停在先读的那一段里
    /// (`followAnchor`)。见 05 章决策 227。
    private var acrossIslandLyrics: some View {
        let band = controller.topRowLyricsWidth, segment = band / 2
        let resting = playback.acrossIslandAlignment
        let line = topRowIslandFrame(bandWidth: band, alignment: Self.lyricSide(resting))
        let sides = NotchTopRowAcrossNotch.sides(line.frame, segment: segment, rightToLeft: line.rightToLeft, spaced: line.spaced)
        let anchor = NotchTopRowAcrossNotch.followAnchor(line.frame, glyphWidth: playback.mainNSFont.pointSize + 2)
        let height = controller.contentTopInset
        func half(shift: CGFloat, leading: CGFloat, trailing: CGFloat) -> some View {
            singleLyricLine(restingAlignment: resting, followAnchorX: anchor)
                .frame(width: line.frame.width, height: height)
                .offset(x: shift)
                .frame(width: segment, height: height, alignment: .leading)
                .clipShape(NotchSegmentClip(leading: leading, trailing: trailing, vertical: Self.segmentBleed))
        }
        return HStack(spacing: 0) {
            half(shift: sides.leftShift, leading: Self.segmentBleed, trailing: -sides.leftTrim)
                .accessibilityHidden(line.rightToLeft)
            Color.clear.frame(width: controller.topRowLineGap)
            half(shift: sides.rightShift, leading: -sides.rightTrim, trailing: Self.segmentBleed)
                .accessibilityHidden(!line.rightToLeft)
        }
    }

    /// 文字带两段朝外、上下各多留出这么宽给字形出框和阴影(同图层行的出血)。
    private static let segmentBleed: CGFloat = 8

    /// 这一句的行视图在文字带上摆在哪(`NotchTopRowAcrossNotch.lineFrame`)。量宽跟画字同一口径:逐字时间轴的词逐个量、首尾相接
    /// (同 `OverlayRowLayout`),没有就整句一段;状态文字一段;间奏三点、♪ 各当一段不拆的(三点的宽按 `lyricContent` 里三点的
    /// 点径和间距算,♪ 按主行字体量)。跟 `lyricContent` 末尾那几支同序同判据,两处要一起改。
    private func topRowLineFrame(bandWidth: CGFloat, split: CGFloat) -> NotchTopRowAcrossNotch.LineFrame {
        let font = playback.mainNSFont
        let pieces: [String]
        if let text = topRowPieces {
            pieces = text
        } else if !isIdleNoTrack, playback.rawGapWindow != nil {
            let dots = playback.mainFontSize * (3 * Self.gapDotSizeRatio + 2 * Self.gapDotSpacingRatio)
            return NotchTopRowAcrossNotch.unbreakableFrame(bandWidth: bandWidth, split: split, width: dots,
                                                           alignment: Self.lyricSide(playback.mainLyricAlignment))
        } else if !isIdleNoTrack {
            let note = MenuBarMarqueeRenderer.width(of: "♪", font: font, lineRightToLeft: false)
            return NotchTopRowAcrossNotch.unbreakableFrame(bandWidth: bandWidth, split: split, width: note,
                                                           alignment: Self.lyricSide(playback.mainLyricAlignment))
        } else {
            return NotchTopRowAcrossNotch.LineFrame(x: 0, width: bandWidth, breakX: nil, leftEnd: split)
        }
        let rightToLeft = LyricTextDirection.isRightToLeft(pieces.joined())
        let boundaries = NotchTopRowAcrossNotch.boundaries(words: pieces) {
            MenuBarMarqueeRenderer.width(of: $0, font: font, lineRightToLeft: rightToLeft)
        }
        return NotchTopRowAcrossNotch.lineFrame(
            bandWidth: bandWidth, split: split, textWidth: boundaries.last?.x ?? 0, boundaries: boundaries,
            alignment: Self.lyricSide(playback.mainLyricAlignment), rightToLeft: rightToLeft, shiftLimit: font.pointSize)
    }

    /// 主行此刻按哪几段排:逐字时间轴的词,没有就是整句一段;没有句子时是状态文字一段。三点、♪ 和没有曲目时 nil。
    private var topRowPieces: [String]? {
        if let words = playback.displayLine?.words, !words.isEmpty { return words.map(\.text) }
        return (playback.displayLine?.plainText ?? topRowStatusText).map { [$0] }
    }

    /// 岛屏上这一句的行视图摆在带的哪里(读的方向,`NotchTopRowAcrossNotch.islandFrame`),量宽同 `topRowLineFrame`。
    /// 三点、♪ 当一段不拆的。
    private func topRowIslandFrame(bandWidth: CGFloat, alignment: LyricDuet.Side)
        -> (frame: NotchTopRowAcrossNotch.LineFrame, rightToLeft: Bool, spaced: Bool) {
        typealias Across = NotchTopRowAcrossNotch
        let font = playback.mainNSFont
        guard let pieces = topRowPieces else {
            let width = playback.rawGapWindow != nil
                ? playback.mainFontSize * (3 * Self.gapDotSizeRatio + 2 * Self.gapDotSpacingRatio)
                : MenuBarMarqueeRenderer.width(of: "♪", font: font, lineRightToLeft: false)
            return (Across.islandFrame(bandWidth: bandWidth, textWidth: isIdleNoTrack ? 0 : width,
                                       boundaries: [.init(x: 0, isWordBreak: true), .init(x: width, isWordBreak: true)],
                                       alignment: alignment, rightToLeft: false, shiftLimit: width), false, false)
        }
        let rightToLeft = LyricTextDirection.isRightToLeft(pieces.joined())
        let boundaries = Across.islandBoundaries(words: pieces, rightToLeft: rightToLeft) {
            MenuBarMarqueeRenderer.width(of: $0, font: font, lineRightToLeft: rightToLeft)
        }
        return (Across.islandFrame(bandWidth: bandWidth, textWidth: boundaries.last?.x ?? 0, boundaries: boundaries,
                                   alignment: alignment, rightToLeft: rightToLeft, shiftLimit: font.pointSize),
                rightToLeft, boundaries.contains { $0.before == .latin })
    }

    var notchSeam: some View {
        ZStack {
            // 岛屏的空当比牌子窄,牌子会露在摄像头孔外面。
            if controller.notchWidth > 0, !controller.island.isIsland, controller.hasTrack {
                Text(verbatim: "Lyrimuse")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(seamTextColor)
                    .padding(.horizontal, 9)
                    .frame(height: min(22, max(14, controller.screenTop - 8)))
                    .background {
                        // 底色跟灵动岛当前主色走(同歌名/音浪那份 accent),上半截叠一层淡白渐变
                        // 加 0.5pt 浅描边当光泽——纯色胶囊贴在纯黑刘海里像一块色卡,加点高光才
                        // 读得出"是个立体的牌子"("颜色跟着灵动岛走,稍微
                        // 加一点光泽有区分度")。
                        Capsule().fill(accentOrWhite)
                            .overlay {
                                Capsule().fill(LinearGradient(
                                    colors: [.white.opacity(0.42), .white.opacity(0.10), .clear],
                                    startPoint: .top, endPoint: .center))
                            }
                            .overlay { Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.5) }
                    }
                    .accessibilityHidden(true)
            }
        }
        .frame(width: controller.notchWidth)
    }

    /// 胶囊字色按底色的 WCAG 相对亮度选黑/白:亮度 > 0.179(黑白两侧对比度相等的临界点)
    /// 时黑字更清楚,否则白字。复用 LocalPlaybackSource 描边取色那套亮度公式,别再写一份。
    private var seamTextColor: Color {
        guard let ns = NSColor(accentOrWhite).usingColorSpace(.sRGB) else { return .black }
        let lum = LocalPlaybackSource.relativeLuminance(
            r: Double(ns.redComponent), g: Double(ns.greenComponent), b: Double(ns.blueComponent))
        return lum > 0.179 ? .black : .white
    }

    /// 播放指示条(音浪)是不是配给了这只耳朵,而且这只耳朵没选播放控制(`NotchEarModule.yieldsEqualizer`):
    /// 三键本身已经在报播放状态,窄宽度下三键的 48pt 也挤不进音浪的 16+5。歌词耳朵照挂,歌词排在音浪内侧(05 章决策 165)。
    /// 这是"音浪贴这只耳朵外缘"唯一的例外,跟哪只耳朵无关。
    private func showsEqualizer(on side: NotchEqualizerEar, module: NotchEarModule) -> Bool {
        module.drawsEqualizer(showsEqualizer: controller.showsEqualizer, equalizerEar: controller.equalizerEar, side: side)
    }

    private var equalizerBars: some View {
        // 窗口看不见时按暂停处理:TimelineView 不会因为窗口被遮住 / orderOut 自己停。
        // 「减弱动态效果」开着也按暂停画:音浪是纯装饰的动画,别的会动的部分(弹簧、出场撑开)都已经为它停了。
        EqualizerBars(color: accentOrWhite, isPlaying: playback.isPlayingNow && surfaceVisible && !reduceMotion,
                      resyncKey: equalizerResyncKey,
                      amplitude: Self.vocalAmplitude(at:),
                      followsAudio: playback.equalizerFollowsAudio)
            .allowsHitTesting(false)
            // 点它开 / 关声音面板。键垫在背后、四边各放宽 `hitOutset`,不改音浪的布局;收起态 / 稳态那份不接点击,
            // 视图身份不随形态变(收放时音浪只跟着耳朵边沿平移)。见 05 章决策 198。
            .background {
                NotchWaveButton(tint: accentOrWhite,
                                enabled: NotchSoundPanel.waveClickable(expanded: controller.isExpanded,
                                                                      quickEditing: controller.quickEditing),
                                open: controller.soundPanelOpen) {
                    controller.toggleSoundPanel()
                }
            }
    }

    /// 音浪的关键帧是按「当前行的逐字 + 锚点外推」预先排好一段的(见 EqualizerBars 头注),这几样
    /// 一变就得按新基准重排:换行(包络跟着新一行的字走)、锚点重发(拖动进度 / 恢复播放)、总偏移。
    private var equalizerResyncKey: Int {
        var h = Hasher()
        let line = playback.currentLine
        h.combine(line?.words?.first?.startMs)
        h.combine(line?.words?.count)
        h.combine(line?.plainText)
        h.combine(playback.anchor?.fetchedAt)
        h.combine(playback.anchor?.progressMs)
        h.combine(playback.anchor?.rate)
        h.combine(playback.lyricsOffsetMs)
        return h.finalize()
    }

    /// 顶行:收起态与稳态/展开态共用这一个 HStack。两只耳朵的 `.frame(width: earWidth)` 随卡片连续动画;收起/稳态之间变的只是
    /// "这只耳朵此刻显示哪个模块、音浪在不在这侧"两个值:
    ///  - 收起:左耳固定封面、右耳固定音浪(iPhone 灵动岛式极简,歌名/播放键都收进 hover 展开卡);
    ///  - 稳态/展开:按设置(`leftEar` / `rightEar` / 音浪贴哪侧)。
    /// 两种形态下模块相同时(比如本来就左耳封面、右耳音浪)视图身份完全不变,连淡入淡出都没有,封面和音浪只是跟着耳朵边沿平移;
    /// 模块不同时,切换发生在耳朵内部、贴着耳朵外缘。别改成两个视图在 VStack 里按 isCollapsed 整行互换:SwiftUI 对离场的那一行按
    /// 离场时的耳宽布局、对刚插入的那一行按目标耳宽布局,两行都从卡片左沿起排,hover 展开的头 ~200ms 里两行的内容各在错的位置上
    /// 淡入淡出(刘海胶囊会漏出来,耳朵里的音浪 / 文字同样错位)。
    /// 音浪在暂停时是静止的矮条(EqualizerBars 自己按 isPlaying 处理),收起态的封面是"刚才在放什么"的余韵;没封面时左耳留空,
    /// 不画占位方块(理由同 artworkThumbnail)。
    ///
    /// 布局细节两条,收起与稳态一致、不随状态变:朝刘海那一侧内缩 `earNotchInset`(收起态 34pt 的耳朵减掉 6 还剩 28,放得下 23pt 的
    /// 封面 / 14pt 的音浪),画着「中间」那一句时朝歌词那一侧内缩 `NotchTopRowLyrics.earLyricGap`(`controller.earInnerInset`);
    /// 左耳内容靠左外缘、右耳靠右外缘(05 章「指示条贴外缘,收放切换时不横跳」)。
    ///
    /// 两耳不等宽时左右耳宽不同(`NotchCardLayout.earWidths`),音浪居中与否也按各自那只耳朵判(05 章决策 160)。
    func topRow(leftEarWidth: CGFloat, rightEarWidth: CGFloat) -> some View {
        let collapsed = controller.isCollapsed
        let inline = controller.isExpanded && controller.usesInlineHeader
        let leftModule: NotchEarModule = collapsed ? .artwork : playback.leftEar
        let rightModule: NotchEarModule = collapsed ? .none : playback.rightEar
        // 没有曲目时不画音浪:停着的音浪只是一排不动的点,看着像「加载中」。
        // 岛屏上放广告时左耳只画喇叭:两样一起放不进让开系统灵动岛之后的耳朵。
        let equalizerOnLeft = !isIdleNoTrack && !collapsed && showsEqualizer(on: .left, module: playback.leftEar)
            && !(controller.island.isIsland && controller.isAdBreakNow)
        let equalizerOnRight = !isIdleNoTrack && (collapsed || showsEqualizer(on: .right, module: playback.rightEar))
        // 音浪**独占**这只耳朵时的位置:非展开态一律贴外缘(左耳最左、右耳最右);只有
        // 卡片顶在宽度下限(最小宽,耳朵窄到音浪几乎填满可视段)时保持居中 —— 那是居中
        // 修好偏心的那个状态,宽度一放开居中就成了"飘在中间"。其余情况(耳朵里还有模块)
        // 本来就贴外缘 —— 那时音浪跟模块是一组,而文字跑马灯溢出时必须从外缘起排,不能居中。
        // **hover 展开态也不居中**(「展开要在最边上」):展开时耳朵宽出一大截,居中
        // 就成了飘在中间 —— 判据与推导见 soloEqualizerInset 的注释。
        // 「歌词放在」是「中间」时一律不居中:下限是为那一句抬上去的,这首被「纯音乐 / 无歌词时收起歌词行」收掉、
        // 中间空着时耳朵宽出一大截,按「顶在下限」居中会往里跳(05 章决策 185)。
        let soloEqualizerLeft = equalizerOnLeft && !controller.isAdBreakNow
            && leftModule == .none
        let soloEqualizerRight = equalizerOnRight && rightModule == .none
        // 岛屏上中间那段归系统灵动岛,往里推会被它盖住,一律贴外缘。
        let yieldsToIsland = controller.island.isIsland
        func soloInset(_ side: NotchEqualizerEar, earWidth: CGFloat) -> CGFloat {
            NotchWidthBounds.soloEqualizerInset(
                earWidth: earWidth, barsWidth: EqualizerBars.width,
                cardPadding: controller.topRowPadding,
                shoulder: controller.island.floats ? 0 : NotchOutline.shoulderRadius(notchHeight: controller.contentTopInset),
                expanded: controller.isExpanded,
                atMinimumWidth: controller.isEarAtMinimumWidth(side) && !controller.placesLyricsInTopRow && !yieldsToIsland)
        }
        func insets(_ module: NotchEarModule, wave: Bool, width: CGFloat) -> (outer: CGFloat, gap: CGFloat) {
            guard !collapsed, !isIdleNoTrack, !controller.isAdBreakNow else { return (0, 0) }
            let content = module.minEarContentWidth(contentTopInset: controller.contentTopInset)
            let bars = wave ? EqualizerBars.width + (module == .none ? 0 : module.equalizerSpacing) : 0
            return controller.earInsets.placement(hasArtwork: module == .artwork, hasEqualizer: wave,
                room: width - controller.earInnerInset - content - bars)
        }
        let left = insets(leftModule, wave: equalizerOnLeft, width: leftEarWidth)
        let right = insets(rightModule, wave: equalizerOnRight, width: rightEarWidth)
        let leftAuto = soloEqualizerLeft ? soloInset(.left, earWidth: leftEarWidth) : 0
        let rightAuto = soloEqualizerRight ? soloInset(.right, earWidth: rightEarWidth) : 0
        return HStack(spacing: 0) {
            // 左耳:模块 + (可选)音浪。音浪贴哪只耳朵可配,
            // 这里跟下面右耳是完全对称的结构——只是音浪在外缘,外缘在左耳是"最左",
            // 所以音浪排在模块**前面**(下面右耳反过来,音浪排在模块后面)。
            // `.none` 不渲染(它是一条空的跑马灯,在 HStack 里会把音浪推到另一头去;要"贴外缘"
            // 靠的是外面那句 .frame(maxWidth:alignment:))。
            // 广告期间左耳的模块换成喇叭,挨音浪按普通模块的间距。
            HStack(spacing: inline ? CGFloat(NotchQuickAction.headerSpacing) :
                    (controller.isAdBreakNow ? NotchMetrics.earWaveSpacing : leftModule.equalizerSpacing)) {
                if equalizerOnLeft {
                    equalizerBars.padding(.trailing, left.gap)
                }
                // 压根没有曲目时左耳固定画 App 图标,
                // 不看配置:这时候除「播放控制」外每个模块都是空的(歌名/歌手/专辑/时长在 metadataText /
                // clockText 里对 isIdleNoTrack 一律回空串,封面为 nil 整块不画),左耳本来就是一片
                // 空白 —— 图标占的是这片空白,不是抢走谁的位置;左耳配了「播放控制」的,没有曲目时
                // 三键也无物可控,一并让位。有曲目的那一刻它让回配置的模块。
                if isIdleNoTrack {
                    // 经 idleEarIcon 再包一层:有「发现新播放器」的信任提议挂着时换成那个播放器的图标。
                    idleEarIcon(alignment: .leading)
                } else if leftModule == .artwork {
                    // 换歌翻牌:封面和广告时的喇叭画在同一枚翻牌里,广告结束、新封面到了,喇叭才能翻成封面。
                    flippingEarArtwork(alignment: .leading, showsAdIcon: controller.isAdBreakNow)
                        .frame(width: inline ? controller.earArtworkSide : nil)
                    if inline { trackInfoTextStack }
                } else if controller.isAdBreakNow {
                    // 广告期间左耳那枚喇叭。不看配置、也不看这一格原本有没有内容:只要识别到是广告,封面部分都用这个替代,不做
                    // "只占空白"那种折中,也不保留播放器给的广告物料图。这条口径覆盖全 App 四个当前曲目封面位(左耳、歌词行末尾、
                    // 歌词窗口封面卡、菜单栏面板那枚),清单与"为什么灵动岛展开头部那枚不用改"见 05 章「广告态」⑦。
                    //
                    // 代价:左耳配了「播放控制」的用户,广告期间那三颗键会被这枚图标顶掉。可接受,hover 展开卡的进度条下方本来就有
                    // 一整排三键(广告期间照旧渲染,见 adStatusColumn 头注)。这跟决策 #30(没有曲目时左耳固定画 App 图标、配了播放
                    // 控制的一并让位)是同一个取舍。收起态自动一并覆盖:上面 `leftModule` 在收起时固定是 `.artwork`。
                    adBreakEarIcon(alignment: .leading)
                } else if leftModule != .none {
                    earContent(leftModule, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // 音浪独占且卡片顶在宽度下限时才往里推(居中于可视耳朵),其余贴外缘
            // (见 soloEqualizerInset)。
            .padding(.leading, max(left.outer, leftAuto))
            // 内缩必须在 .frame(width:) **之前** —— 之后加等于把耳朵整体变宽 6pt,
            // 三段就不再严丝合缝铺满,背景形状/刘海空当会跟着错位。
            .padding(.trailing, controller.earInnerInset)
            .frame(width: leftEarWidth)

            // 刘海本身的空当——物理硬件不发光区域。那枚肉眼看不见的彩蛋(notchSeam)
            // **不画在这一行里**,而是钉在 body 的 ZStack 顶部居中,这里只留空当的宽度(理由见 notchGap)。
            notchGap

            // 右耳:模块 + (可选)音浪。控制键不放耳朵里:岛是 hover 展开的,光标到达耳朵之前岛已经展开,完整三键就在展开卡的
            // 进度条下方(见 expandedContent),耳朵里再留一枚播放键是重复目标。
            HStack(spacing: rightModule.equalizerSpacing) {
                if inline {
                    inlineQuickActions
                } else if rightModule != .none {
                    earContent(rightModule, alignment: .trailing)
                }
                if equalizerOnRight {
                    equalizerBars.padding(.leading, right.gap)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, max(right.outer, rightAuto))
            .padding(.leading, controller.earInnerInset) // 理由同左耳,见 earInnerInset
            .frame(width: rightEarWidth)
        }
        // 展开态收到跟下面那一列内容同一条边界(见 topRowPadding),跟卡片同一条弹簧过去。
        .padding(.horizontal, controller.topRowPadding)
    }

    // MARK: - 耳朵里的可配模块

    /// 一只耳朵里画什么。`alignment` 是**耳朵**的属性(左耳靠左、右耳靠右),不是模块的。
    ///
    /// 三条约束,每条都对应本仓一处既有做法:
    ///
    /// ① **只有时间类模块才套 `TimelineView`。** 给歌名/歌手/专辑也套一个时钟纯属白付(见 NotchPlayback 的头注)。
    ///
    /// ② **没有锚点就不排表**,静态画冻结值 —— 跟本仓既有的**存在性门**同一个做法(`NotchScrubber`
    ///    和歌词窗口那条进度都是 `if let anchor` 才挂表)。暂停/没在播放时 `LocalPlaybackSource`
    ///    会把 anchor 置 nil,于是这一格退回 `pausedPositionMs` 的冻结读数、一次表都不排。
    /// 这条不是可选优化:设置页那块编辑台渲染的是**同一份**视图,而它的替身 chrome 把
    ///    `isCollapsed` 写死 false、暂停着也照样画耳朵 —— 没有这道门,只要有人把耳朵配成时间类,
    ///    设置页开着就会每秒空转一次,哪怕歌是停着的。
    ///
    /// ③ **周期起点按锚点对齐到"曲目位置的整秒"**,步长按倍速取 `1/rate`(见
    ///    `NotchTimeFormat.clockSchedule`)。钉在**墙钟**整秒上是不行的:曲目位置的整秒边界跟
    ///    墙钟整秒无关,两者的相位差在一条锚点的生命周期里是**常量** —— 也就是说 hover 展开时
    ///    耳朵可能整首歌都比正下方那条迷你进度条**慢 1 秒**(耳朵 1:23、进度条 1:24 长期并排),
    ///    而不是偶尔闪一下。对齐之后两处读数同源同相。
    /// 别顺手把 `clockText` 里的 `Date()` 换成 `context.date`:对齐之后 tick 恰好落在边界上,
    ///    用调度时刻采样有可能因为亚毫秒取整读回旧的那一秒;实际派发比调度晚几毫秒,`Date()`
    ///    反而落在边界的正确一侧。
    @ViewBuilder
    private func earContent(_ module: NotchEarModule, alignment: Alignment) -> some View {
        switch module {
        case .artwork:
            flippingEarArtwork(alignment: alignment, showsAdIcon: false)
        case .controls:
            earControls(alignment: alignment)
        case .elapsed, .remaining:
            if let anchor = playback.anchor, surfaceVisible {
                TimelineView(NotchTimeFormat.clockSchedule(
                    for: anchor, countdownFromMs: module == .remaining ? playback.currentDurationMs : nil)) { _ in
                    earText(clockText(module), module: module, alignment: alignment)
                }
            } else {
                earText(clockText(module), module: module, alignment: alignment)
            }
        case .playCount:
            // 广告、电台口白期间没有「这首」可数(口白时歌名耳朵已换成台名)。
            if !isIdleNoTrack, !playback.isCurrentTrackAdBreak, radioTalkStation == nil {
                NotchEarPlayCount(title: playback.title, artist: playback.artist, tint: accentOrWhite, alignment: alignment)
            }
        case .player:
            if !isIdleNoTrack {
                NotchEarPlayerIcon(side: NotchMetrics.earAppIconSide(contentTopInset: controller.contentTopInset),
                                   scale: max(1, displayScale), alignment: alignment,
                                   trackKey: "\(playback.artist)|\(playback.title)")
            }
        case .lyrics, .currentLine, .nextLine:
            earLyricLine(alignment: alignment)
        case .title, .artist, .album, .none:
            earText(metadataText(module), module: module, alignment: alignment)
        }
    }

    /// 耳朵里的歌词:句子放得下时按「耳朵歌词对齐」贴刘海那一侧或屏幕外侧(`NotchEarLyricsAlignment`),放不下时从句首排起。
    /// 有句子时走图层行(`earLyricRow`):当前句逐字填色 / 按进度滚动,等着的那句停着不滚。只在稳态画(`showsEarLyrics`),
    /// 常驻只切透明度,展开 / 收回时不重建图层。画哪一句看两只耳朵的配置(`NotchEarLyricLines.resolve`)。见 05 章决策 159、163。
    ///
    /// 每只耳朵只有一个图层行,按句子认身份(`id`):两耳都选「歌词」时等着的那句轮到它时身份不变、同一个视图原地开始填色;
    /// 换了一句才换视图,新来的等待句淡入、走掉的当场消失(淡出会在这只耳朵里留残影)。别改回两份常驻切透明度:藏着的那份按层
    /// 停表、不跟着换句,露出来那一刻先画一帧上一轮那句的图再换成新句,看起来是这一句跳了一下。见 05 章决策 169。
    @ViewBuilder
    private func earLyricLine(alignment: Alignment) -> some View {
        let leftEar = alignment.horizontal == .leading
        let side = playback.earLyricsAlignment.side(leftEar: leftEar)
        let left = playback.leftEar.earLyric, right = playback.rightEar.earLyric
        let lines = NotchEarLyricLines.resolve(left: left, right: right, currentOnLeft: playback.earLyricsCurrentOnLeft)
        let kind = (leftEar ? lines.left : lines.right) ?? .current
        let line = kind == .current ? playback.displayLine : playback.followingLine
        Group {
            if let line, let spec = earLyricRow(line, kind: kind, side: side) {
                earLyricRowView(spec)
                    .modifier(NotchEarLyricFadeIn(fades: kind == .next && !reduceMotion))
                    .id(spec.lineKey)
            } else if kind == .current {
                singleLyricLine(restingAlignment: side == .leading ? .leading : .trailing)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(NotchCardLayerActive(active: controller.showsEarLyrics))
    }

    /// 耳朵里那枚封面(`NotchEarArtworkFlip`):换歌后新封面到了、控制器揭晓了这一首(歌名掉下来的那一拍)翻一下,
    /// 一直开着、不看设置。`showsAdIcon` 只有左耳会传 true —— 喇叭也画在这枚翻牌里,广告结束才能翻成封面。
    ///
    /// 尺寸走**收起态那一枚**的公式(`contentTopInset − 10`,约 23pt),**不是**歌词行末尾
    /// 那枚 32pt 的:耳朵只有 `contentTopInset` 那么高,32pt 塞进来上下一点余量都不剩(见 artworkThumbnail 上方)。
    ///
    /// 没有封面数据时**整块不画**(不摆占位方块)—— 跟歌词行末尾那枚同一个取舍,理由见那边。
    private func flippingEarArtwork(alignment: Alignment, showsAdIcon: Bool) -> some View {
        let side = controller.earArtworkSide
        return NotchEarArtworkFlip(
            title: playback.title, artist: playback.artist,
            artworkImage: playback.artworkImage, highResImage: playback.highResArtworkImage,
            overrideImage: radioTalkStation?.image, isAdBreak: showsAdIcon,
            isRevealed: controller.revealsTrack(NotchTrackDropRules.key(
                title: playback.title, artist: playback.artist, isAdBreak: playback.isCurrentTrackAdBreak)),
            alignment: alignment, animated: !reduceMotion,
            artwork: { artworkThumbnail($0, side: side) },
            adIcon: { adBreakEarIconContent })
    }

    /// 广告期间左耳那枚喇叭。
    ///
    /// 符号沿用 `adStatusColumn` 和「没能跳过这条广告」瞬态横幅里的同一枚 `megaphone.fill` ——
    /// 同一件事在这张卡上不该出现两种画法。前景色也跟那一行同口径(`accentOrWhite` 七成不透明
    /// + 同一道投影);广告期间底已经是纯黑(见 body 里那层 `Color.black`),七成白在纯黑上足够清楚。
    ///
    /// 不接点击:它是个状态标记,不是按钮 —— 广告期间真正能点的那件事(「跳过广告」)有自己的键,
    /// 在展开卡的状态行右侧,见 `adStatusColumn`。读屏也不念(装饰元素):同一行的「广告中 · 还剩
    /// 0:20」已经把这件事说清楚了,再念一遍是重复。
    private func adBreakEarIcon(alignment: Alignment) -> some View {
        adBreakEarIconContent.frame(maxWidth: .infinity, alignment: alignment)
    }

    /// 喇叭本体(不含占满耳朵的那层 frame):换歌翻牌那枚翻牌里也画它。
    @ViewBuilder
    private var adBreakEarIconContent: some View {
        let hint = showsAdSkipHint
        NotchEarAdIconGlyphs(side: controller.adEarIconSize(hint: hint), hint: hint)
        .foregroundStyle(accentOrWhite.opacity(0.7))
        .notchTextShadow()
        // 喇叭本身是装饰(同一行的「广告中 · 还剩 0:20」已经说清楚了);带上提示之后这一组就有了
        // 独立信息 —— 稳态下它**是**读屏用户唯一能知道"这条能跳"的地方,所以这时候要念。
        .accessibilityHidden(!hint)
        .accessibilityLabel(hint ? L10n.t("此广告可跳过") : "")
    }

    /// 稳态下要不要在左耳那枚喇叭旁边补一枚「可跳过」提示(「这个按钮目前只在展开
    /// 状态有;帮我在灵动岛歌词行那里也加一个,虽然移动上去就展开了,但是可以起到提示可以跳过的作用」)。
    ///
    /// 两道门,都是"别把同一件事说两遍":
    ///  ① **展开态不画** —— 那时 `adStatusColumn` 右端就是那颗真的「跳过广告」键,再加一枚图标是重复。
    ///  ② **稳态歌词行画得出来时也不画** —— 开着「显示歌词」的人,稳态那份 `lyricRow` 渲染的就是
    ///     `adStatusColumn`(带真键),同理重复。关着的人稳态只剩顶行,那枚喇叭是广告这件事在卡上
    ///     唯一的落点,提示只能挂在它旁边。
    ///
    /// 刻意**只是个标记、不接点击**:稳态下指针一压上来卡片就展开了,这一格根本没有"被点到"的时机,
    /// 做成按钮只会是又一段永不触发的死代码(同喇叭那条、同悬浮窗那排按钮为什么不是 Button)。
    private var showsAdSkipHint: Bool {
        playback.canSkipAd && !controller.isExpanded && !controller.showsLyrics
    }

    /// 没有曲目时左耳里的 App 图标。
    ///
    /// 图标是 bundle 里的 AppIcon.icns(节日里是跟程序坞同一张节日图;`NotchOwnAppIcon` 在后台读,读好之前这一格空着),但**不**直接
    /// `Image(nsImage:).resizable()` 缩 —— 那样 1024px 那档位图会被
    /// SwiftUI 一步线性采样到 ~52px,圆角和音符边缘全是台阶("很有锯齿感")。现在按「pt 边长 × 显示倍率」预先光栅化
    /// 一次(`NotchIdleAppIcon.rasterize`,高质量重采样、按像素边长缓存),`Image(decorative:scale:)` 逐像素
    /// 贴上去,运行期零缩放。不裁圆角、不描边、不投影 —— 它自己就是一枚带圆角方块的 macOS 图标,再套
    /// 一层 `artworkThumbnail` 那圈处理会把它的形状裁掉一截。节日图的帽子会伸到这一格外面,同样不许裁。
    ///
    /// 只是一个"我在这儿"的标记,不接点击:没有曲目时点它能做的事(打开歌词窗口 / 设置)在
    /// hover 展开卡和菜单栏里都有,这里再接一遍是重复目标;读屏也不念(装饰元素)。
    /// 尺寸见 `NotchChromeSource.idleEarIconSide`。
    @ViewBuilder
    func idleAppIcon(alignment: Alignment) -> some View {
        let side = controller.idleEarIconSide
        let scale = max(1, displayScale)
        NotchOwnAppIconImage(pixelSide: Int((side * scale).rounded()), scale: scale)
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, alignment: alignment)
            .accessibilityHidden(true)
    }

    /// 耳朵里那一排播放控制键。
    ///
    /// 尺寸沿用 `controlButton` 的 `primary` 两档默认值(侧键 glyph 9.5 / 命中 15,播放键 11 / 18)。展开卡里那一排是 22pt,
    /// 比这里大一号,是刻意的(那儿是真正会被点的地方)。
    ///
    /// 横向账(min 宽度下也要放得下):三键 15+18+15 = 48pt,`spacing: 0` —— 命中框本身就比
    /// 图标大一圈(15 的框装 9.5 的图标,两侧各 2.75pt),再加间距会白白撑宽。而耳朵最窄是
    /// **70pt**(`NotchLyricsWindowController.minEarWidth`,宽度滑杆的下界就是按它算的),
    /// 减掉朝刘海那侧 6pt 的内缩还有 64pt,放得下。右耳还要再减音浪那 14pt + 5pt 间距 = 45pt
    /// —— 放不下,所以右耳选控制键时**音浪让位**(见 topRow)。
    private func earControls(alignment: Alignment) -> some View {
        HStack(spacing: 0) {
            controlButton("backward.fill", command: .previous) { MusicPlaybackController.previousTrack() }
            controlButton(playback.isPlayingNow ? "pause.fill" : "play.fill", primary: true) {
                // 乐观回声版:歌词窗封面缩放/图标点击即动(见 userTogglePlayPause)。
                PlaybackCoordinator.shared.userTogglePlayPause()
            }
            controlButton("forward.fill", command: .next) { MusicPlaybackController.nextTrack() }
        }
        .frame(maxWidth: .infinity, alignment: alignment)
    }

    /// 三个元数据模块的取值。
    ///
    /// 三条既有规矩原样保留,别在加模块时顺手丢掉:
    ///   ① **广告插播**:歌名位写「广告中」,不展示广告物料的名字;
    ///      歌手/专辑在广告期间一律留空 —— 广告没有"歌手"可言,画上去是假信息。
    ///   ② **压根没有曲目时留白**,不摆 ♪("那个无意义的音符不要占位置")。
    ///   ③ 歌名为空时的 ♪ 兜底只在"有曲目但拿不到歌名"这种边角才到得了,保留。
    func metadataText(_ module: NotchEarModule) -> String {
        if isIdleNoTrack { return "" }
        let isAd = playback.isCurrentTrackAdBreak
        // 口白:歌名位换成台名,
        // 歌手/专辑留空 —— 理由跟广告那条一模一样,口白没有"歌手"可言,画上去是假信息。
        // 抓不到台卡(`radioTalkStation` 为 nil)就整条不生效,还显示上一首,见 RadioStationCard。
        let station = radioTalkStation
        switch module {
        case .title:
            if isAd { return L10n.t("广告中") }
            if let station { return station.name }
            return playback.displayTitle.isEmpty ? "♪" : playback.displayTitle
        case .artist: return (isAd || station != nil) ? "" : playback.displayArtist
        case .album: return (isAd || station != nil) ? "" : playback.displayAlbum
        // 非文本模块不走这条路(见 earContent 的分发),这里只是把 switch 补齐。
        case .artwork, .controls, .elapsed, .remaining, .playCount, .player, .lyrics, .currentLine, .nextLine, .none: return ""
        }
    }

    /// 口白期间顶替曲目卡的台名 / 台标。抓不到台卡就是 nil —— 那时一切照旧(还显示上一首),
    /// 宁可保持现状也不要编一个台名出来,判据与实测见 `RadioStationCard`。
    var radioTalkStation: (name: String, image: NSImage?)? {
        guard playback.isRadioTalkBreak, let name = playback.radioStationName, !name.isEmpty else { return nil }
        return (name, playback.radioStationImage)
    }

    /// 歌词行、展开头部那两枚封面画哪张图:电台口白期间换台标,其余高清图优先、退到普通那张。
    var displayedArtworkImage: NSImage? {
        radioTalkStation?.image ?? playback.highResArtworkImage ?? playback.artworkImage
    }

    /// 已播 / 剩余。位置口径跟卡片里那条迷你进度条同源:锚点外推 ?? 暂停冻结位置;歌词时间轴
    /// 偏移**不适用**(那是歌词的事,不是播放进度的事,别顺手加上去)。时长未知(播客/流)时
    /// 剩余算不出来,整块留白而不是画个 `--:--` 占位 —— 不为拿不到的数据编一个占位符,跟预览
    /// 那条"不编造假进度"是同一个态度。
    ///
    /// 同源**不等于**逐帧同值,两处已知的差:
    ///   - **拖动进度条时**:进度条画的是拖到哪儿(它自己的 `@GestureState`,私有),耳朵画的仍是
    ///     真实播放位置。不把拖动状态提上来是刻意的 —— 那要么把私有手势状态提到整卡这一层
    ///     (整卡跟着每个指针事件重估,正是那轮性能审计修掉的东西),要么再拉一条通道。
    ///   - **剩余时长的时长来源**:这里和进度条都用在放那一版的时长(`playback.currentDurationMs`,进度条经
    ///     `ProgressAnchor.shownDurationMs`)。改任一处时对一下另一处。
    ///
    /// **广告插播时照常显示**,不套用 `metadataText` 那条"广告期间歌手/专辑留空"的规矩:
    /// 位置和时长在广告期间是播放器对广告物料的真实读数,不是假信息;清空反而会让耳朵跟正下方
    /// 那条进度条自相矛盾。
    private func clockText(_ module: NotchEarModule) -> String {
        guard !isIdleNoTrack else { return "" }
        guard let position = playback.anchor?.extrapolatedPositionMs(now: Date())
                ?? playback.pausedPositionMs else { return "" }
        switch module {
        case .elapsed:
            return NotchTimeFormat.mmss(ms: position)
        case .remaining:
            guard let total = playback.currentDurationMs, total > 0 else { return "" }
            return "-" + NotchTimeFormat.mmss(ms: max(0, total - position))
        default:
            return ""
        }
    }

    /// 耳朵里那一行字。跑马灯的 id 用**显示串**本身 —— 换了内容才重新测量/重新开始滚动。
    /// 跑马灯走图层(`LayerMarquee`),按窗口可见性停(05 章决策 99)。
    ///
    /// 等宽数字**只给时间类**。给歌名/歌手/专辑也套上的话,带数字的名字("M83"、
    /// "24K Magic")字形会被静默改掉 —— 而前提是"默认配置逐像素稳定"。
    /// 时间类必须套:不套的话每秒跳一格数字宽度就变、整行跟着抖。
    /// 条件收进 **Font 值本身**(`Font.monospacedDigit()` 返回 Font),不走 `if/else` 也不走
    /// `ViewModifier` + `AnyView`:那两种都会在视图树上多一层类型/身份变化,而这里变的只是
    /// 一个字体属性。别为「避免分支切换整块重建」改回 modifier:`isClock` 一变,上面 `earContent` 的分支本来就先换了,
    /// 子树无论如何都要重建。
    private func earText(_ text: String, module: NotchEarModule, alignment: Alignment) -> some View {
        let base: Font = switch module {
        case .title: playback.mainFont
        case .artist: playback.mainDetailFont
        default: .system(size: 11.5, weight: module.isPrimary ? .semibold : .medium)
        }
        return LayerMarquee(id: text, restingAlignment: alignment, isActive: surfaceVisible) {
            Text(text)
                .font(module.isClock ? base.monospacedDigit() : base)
                .foregroundStyle(accentOrWhite.opacity(module.isPrimary ? 0.85 : 0.6))
                .lineLimit(1)
        }
    }
}

/// 文字带一段的裁剪框:视图自己的框,往指定几侧多留出一截(字形出框、阴影),负数是往里收(左段收到 `leftEnd`)。
private struct NotchSegmentClip: Shape {
    let leading: CGFloat
    let trailing: CGFloat
    let vertical: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - leading, y: rect.minY - vertical,
                    width: rect.width + leading + trailing, height: rect.height + 2 * vertical))
    }
}

/// 广告期间左耳那枚喇叭的字形,带「可跳过」提示时后面跟一枚 `forward.end.fill`;颜色、投影、读屏由调用方加。顶行歌词给左耳留位
/// 量的就是这个视图(`width`),改字形、字号或间距两边一起变。见 05 章决策 177。
struct NotchEarAdIconGlyphs: View {
    let side: CGFloat
    let hint: Bool

    var body: some View {
        HStack(spacing: side * 0.22) {
            Image(systemName: "megaphone.fill")
                .font(.system(size: side, weight: .semibold))
            if hint {
                // 比喇叭小一号、再淡一点:它是**附注**(这条广告能跳),不是这一格的主语(在放广告)。
                // 符号跟展开卡那颗「跳过广告」键同一枚 `forward.end.fill` —— 同一件事在这张卡上
                // 不该出现两种画法(同喇叭那条)。
                // 0.78:喇叭 ~13pt 时这枚约 10pt,跟悬浮窗那排非主按钮的 10.5pt 同量级(那是这个
                // 仓库验过的"小到不挡视线、又还认得出"的下界),再小就开始糊成一个点。
                Image(systemName: "forward.end.fill")
                    .font(.system(size: side * 0.78, weight: .semibold))
                    .opacity(0.85)
            }
        }
    }

    /// 排出来的宽跟字号的比(取各档字号里最大的),不带 / 带「可跳过」提示。收字号时按它估宽,不在视图更新途中现量。
    static let widthPerSide: CGFloat = 1.5
    static let hintWidthPerSide: CGFloat = 2.66

    @MainActor private static var widths: [String: CGFloat] = [:]

    /// 这枚喇叭在这档刘海高度下排出来多宽,按字号和带不带提示缓存。
    @MainActor static func width(contentTopInset: CGFloat, withSkipHint: Bool) -> CGFloat {
        let side = NotchMetrics.earAdIconSize(contentTopInset: contentTopInset)
        let key = "\(side)|\(withSkipHint)"
        if let cached = widths[key] { return cached }
        let width = NSHostingController(rootView: Self(side: side, hint: withSkipHint))
            .sizeThatFits(in: CGSize(width: 1000, height: 1000)).width
        widths[key] = width
        return width
    }
}
