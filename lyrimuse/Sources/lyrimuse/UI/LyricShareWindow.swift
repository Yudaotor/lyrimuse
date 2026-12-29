import AppKit
import LyrimuseCore
import SwiftUI
import UniformTypeIdentifiers

// 「分享歌词」独立窗口(`Window(id: "lyrics-share")`,见 App.swift):歌词窗口「⋯ › 分享歌词…」和深链 `lyrics-share` 开它。
// 左边勾要分享的句子(`LyricShareCard`,不限句数),右边是出图的预览,底下三个开关(译文 / 读音 / Lyrimuse 标识)和拷贝、保存、分享。
// 打开时按正在放的那首取一份快照,开着期间不跟着换歌;再点一次「分享歌词…」重取(`AppActions.lyricShareRefreshRequests`)。
// 卡片背景是歌词窗口那套封面图层画成的一帧(`WindowBackgroundLayers.stillImage`),出图 1080 宽、至少 1350 高。见 07 章决策 180。
struct LyricShareWindow: View {
    @State private var snapshot: Snapshot?
    @State private var selection: [String] = []
    @State private var showsTranslation = true
    @State private var showsRomanization = false
    @State private var showsBrand = true
    /// 读音标在字的上方还是下方:窗口开着时跟着设置页「注音位置」变,改了就重画。
    @State private var readingPosition = AppSettings.shared.perWordReadingPosition
    @State private var feedback: String?
    /// 出好的图,按「选了哪几句 + 三个开关 + 注音位置 + 第几份快照」记(`RenderKey`):提示文字这类不改图的状态变了不重画,
    /// 拷贝 / 保存 / 分享用同一张。句子多时一张图几千像素高,每次重画都压在主线程上。
    @State private var rendered: (key: RenderKey, image: NSImage?)?
    @State private var snapshotGeneration = 0
    @ObservedObject private var languageSettings = AppLanguageObserver.shared
    /// 署名里的 Lyrimuse 图标在后台读,读好之前出的图那一格是空的;读好时 `RenderKey` 变了,重画一张。
    @ObservedObject private var appIcons = AppIconCache.shared

    private struct RenderKey: Equatable {
        let generation: Int
        let selection: [String]
        let showsTranslation: Bool
        let showsRomanization: Bool
        let showsBrand: Bool
        let readingPosition: PerWordReadingPosition
        let brandIconLoaded: Bool
    }

    private var renderKey: RenderKey {
        RenderKey(generation: snapshotGeneration, selection: selection, showsTranslation: showsTranslation,
                  showsRomanization: showsRomanization, showsBrand: showsBrand, readingPosition: readingPosition,
                  brandIconLoaded: showsBrand && appIcons.own != nil)
    }

    struct Snapshot {
        let title: String
        let artist: String
        let artwork: NSImage?
        let background: NSImage?
        let lines: [LyricShareCard.Line]
        let credit: LyricsCredit?
    }

    var body: some View {
        Group {
            if let snapshot, !snapshot.lines.isEmpty {
                content(snapshot)
            } else {
                ContentUnavailableView(
                    snapshot == nil || snapshot?.title.isEmpty == true ? L10n.t("当前无正在播放的歌曲") : L10n.t("当前无歌词"),
                    systemImage: "music.note")
            }
        }
        .frame(minWidth: 760, minHeight: 560)
        .navigationTitle(L10n.t("分享歌词"))
        .task { load() }
        .onReceive(AppActions.shared.lyricShareRefreshRequests) { load() }
        .onReceive(AppSettings.shared.$perWordReadingPosition.removeDuplicates()) { readingPosition = $0 }
    }

    private func content(_ snapshot: Snapshot) -> some View {
        HStack(spacing: 0) {
            lineList(snapshot)
                .frame(width: 300)
            Divider()
            // 预览先用上一张(新的那张在下面的 .task 里画好就换),不然每勾一句都先闪一帧空白;拷贝 / 保存走 currentImage 取最新的。
            let image = selection.isEmpty ? nil : rendered?.image
            let actions = LyricShareCard.Actions(selectionCount: selection.count,
                                                 imageIsCurrent: rendered?.image != nil && rendered?.key == renderKey)
            VStack(spacing: 16) {
                // 预览就是出图本身(句子多了图会变高),缩到放得下。
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                            .accessibilityLabel(L10n.t("预览"))
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.secondary.opacity(0.08))
                            .aspectRatio(LyricShareCardView.size, contentMode: .fit)
                            .overlay {
                                if selection.isEmpty {
                                    Text(L10n.t("在左侧选择句子后，图片会显示在这里"))
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                        .padding(.horizontal, 24)
                                }
                            }
                    }
                }
                .frame(maxWidth: 360, maxHeight: .infinity)
                HStack(spacing: 14) {
                    Toggle(L10n.t("译文"), isOn: $showsTranslation)
                        .disabled(!snapshot.lines.contains { $0.translation != nil })
                    Toggle(L10n.t("读音"), isOn: $showsRomanization)
                        .disabled(!snapshot.lines.contains { $0.romanization != nil })
                    Toggle(L10n.t("Lyrimuse 标识"), isOn: $showsBrand)
                }
                .toggleStyle(.checkbox)
                HStack(spacing: 10) {
                    Button(L10n.t("拷贝图片")) { copy(snapshot) }
                        .disabled(!actions.canExport)
                    Button(L10n.t("保存图片…")) { save(snapshot) }
                        .disabled(!actions.canExport)
                    // 点不了时留在原位变灰,别拿掉:拿掉的话另两颗跟着挪位。
                    let shared = Image(nsImage: image ?? NSImage())
                    ShareLink(item: shared, preview: SharePreview(snapshot.title, image: shared)) {
                        Text(L10n.t("分享…"))
                    }
                    .disabled(!actions.canShare)
                }
                .settingsGlassButtons()
                Text(feedback ?? " ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .task(id: renderKey) { rendered = (renderKey, render(snapshot)) }
        // 图变了(换句子、动开关、改注音位置),剪贴板里还是旧的那张,底下的「已拷贝」跟着清掉。
        .onChange(of: renderKey) { feedback = nil }
    }

    /// 当前这份图(没出过或已经过期时现画一张)。
    @MainActor private func currentImage(_ snapshot: Snapshot) -> NSImage? {
        if let rendered, rendered.key == renderKey { return rendered.image }
        let image = render(snapshot)
        rendered = (renderKey, image)
        return image
    }

    private func lineList(_ snapshot: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.t("选择要分享的句子"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(snapshot.lines) { line in
                            lineRow(line, in: snapshot)
                                .id(line.id)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
                .onAppear { scrollToSelection(proxy) }
                // 窗口开着时再点一次「分享歌词…」会重取快照。等这一帧把新的行排好再滚,同一帧里滚用的是旧的行。
                .onChange(of: snapshotGeneration) {
                    DispatchQueue.main.async { scrollToSelection(proxy) }
                }
            }
        }
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy) {
        if let first = selection.first { proxy.scrollTo(first, anchor: .center) }
    }

    private func lineRow(_ line: LyricShareCard.Line, in snapshot: Snapshot) -> some View {
        let on = selection.contains(line.id)
        return Button {
            selection = LyricShareCard.toggled(selection, line.id, order: snapshot.lines.map(\.id))
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(on ? Color.accentColor : Color.secondary.opacity(0.6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: LyricTextDirection.paragraphPrefix(line.text) + line.text)
                        .font(.system(size: 13))
                    if let tr = line.translation {
                        Text(verbatim: LyricTextDirection.directed(tr)).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor.opacity(0.12) : .clear))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func card(_ snapshot: Snapshot) -> LyricShareCardView.Card {
        let picked = snapshot.lines.filter { selection.contains($0.id) }
        return LyricShareCardView.Card(
            title: snapshot.title, artist: snapshot.artist, artwork: snapshot.artwork, background: snapshot.background,
            lines: picked, showsTranslation: showsTranslation, showsRomanization: showsRomanization,
            showsBrand: showsBrand, readingPosition: readingPosition, credit: snapshot.credit)
    }

    @MainActor private func render(_ snapshot: Snapshot) -> NSImage? {
        guard !selection.isEmpty else { return nil }
        let renderer = ImageRenderer(content: LyricShareCardView(card: card(snapshot)))
        renderer.proposedSize = ProposedViewSize(width: LyricShareCardView.size.width, height: nil)
        renderer.scale = LyricShareCard.pixelWidth / LyricShareCardView.size.width
        return renderer.nsImage
    }

    @MainActor private func copy(_ snapshot: Snapshot) {
        guard let image = currentImage(snapshot) else { return }
        NSPasteboard.general.clearContents()
        // 写不进剪贴板时不说「已拷贝」。
        let copied = NSPasteboard.general.writeObjects([image])
        if copied { TelemetryActivity.shared.noteAction(.shareCard) }
        feedback = copied ? L10n.t("已拷贝") : nil
    }

    @MainActor private func save(_ snapshot: Snapshot) {
        guard let image = currentImage(snapshot), let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = LyricShareCard.fileName(title: snapshot.title, artist: snapshot.artist)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try png.write(to: url, options: .atomic)
            TelemetryActivity.shared.noteAction(.shareCard)
            feedback = L10n.t("已保存")
        } catch {
            feedback = L10n.t("保存失败，请重试")
        }
    }

    /// 按正在放的那首取快照。开关初值跟歌词窗口当前显不显示译文、读音走;标识默认开。
    @MainActor private func load() {
        let playback = PlaybackCoordinator.shared
        // 电台口白、广告期间歌词窗口挡着歌词(`allLines` 还是上一首的),标题封面却已经换成台名台标:不给分享,显示「当前无歌词」。
        let onHold = playback.isRadioTalkBreak || playback.isCurrentTrackAdBreak
        let lines = onHold ? [] : LyricShareCard.lines(from: playback.allLines) { text, timeMs in
            LocalPlaybackSource.shared.romanizationGroups(lineText: text, timeMs: timeMs)
        }
        let artwork = playback.highResArtworkImage ?? playback.artworkImage
        let background = playback.windowBackgroundLayers?.stillImage(size: LyricShareCardView.size)
            ?? artwork.flatMap { LyricShareCardView.blurredBackground($0, size: LyricShareCardView.size) }
        snapshot = Snapshot(title: playback.displayTitle, artist: playback.displayArtist, artwork: artwork,
                            background: background, lines: lines, credit: playback.currentLyricsCredit)
        snapshotGeneration += 1
        selection = LyricShareCard.initialSelection(
            lines: lines, allLineIDs: playback.allLines.map(\.id), currentIndex: playback.currentLineIndex)
        let settings = AppSettings.shared
        showsTranslation = settings.showTranslation && lines.contains { $0.translation != nil }
        showsRomanization = settings.showRomanization && lines.contains { $0.romanization != nil }
        showsBrand = true
        feedback = nil
    }
}

/// 分享卡片本体:封面和歌名歌手在上,选中的几句在中间,标识在右下。按 540 点宽排版、出图时放大到 1080 宽;高度至少
/// 675 点(4:5),句子多了按内容加高,不截断。
struct LyricShareCardView: View {
    static let size = CGSize(width: 540, height: 675)

    struct Card {
        let title: String
        let artist: String
        let artwork: NSImage?
        let background: NSImage?
        let lines: [LyricShareCard.Line]
        let showsTranslation: Bool
        let showsRomanization: Bool
        let showsBrand: Bool
        let readingPosition: PerWordReadingPosition
        let credit: LyricsCredit?
    }

    let card: Card

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Spacer(minLength: 40)
            lyricBlock(fontSize: LyricShareCard.fontSize(lineCount: card.lines.count))
            Spacer(minLength: 40)
            creditNote
            brand
        }
        .padding(48)
        .frame(width: Self.size.width)
        .frame(minHeight: Self.size.height)
        .background {
            ZStack {
                backgroundLayer
                Color.black.opacity(0.12)
            }
        }
        .clipped()
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var backgroundLayer: some View {
        if let background = card.background {
            Image(nsImage: background).resizable().scaledToFill()
        } else {
            LinearGradient(colors: [Color(white: 0.22), Color(white: 0.08)], startPoint: .top, endPoint: .bottom)
        }
    }

    private var header: some View {
        HStack(spacing: 18) {
            if let artwork = card.artwork {
                Image(nsImage: artwork)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 100, height: 100)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 15, y: 4)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(card.title)
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(.white)
                Text(card.artist)
                    .font(.system(size: 17))
                    .foregroundStyle(.white.opacity(0.72))
            }
            .lineLimit(2)
        }
    }

    private func wholeLineReading(_ roma: String, fontSize: CGFloat) -> some View {
        Text(roma)
            .font(.system(size: fontSize * 0.5))
            .foregroundStyle(.white.opacity(0.72))
    }

    private func lyricBlock(fontSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: fontSize * 0.85) {
            ForEach(card.lines) { line in
                VStack(alignment: .leading, spacing: fontSize * 0.2) {
                    if card.showsRomanization, let groups = line.rubyGroups {
                        rubyLine(groups, fontSize: fontSize)
                    } else {
                        let roma = card.showsRomanization ? line.romanization : nil
                        let romaAbove = card.readingPosition == .above
                        if romaAbove, let roma {
                            wholeLineReading(roma, fontSize: fontSize)
                        }
                        Text(verbatim: LyricTextDirection.paragraphPrefix(line.text) + line.text)
                            .font(.system(size: fontSize, weight: .bold))
                            .foregroundStyle(.white)
                        if !romaAbove, let roma {
                            wholeLineReading(roma, fontSize: fontSize)
                        }
                    }
                    if card.showsTranslation, let tr = line.translation {
                        Text(verbatim: LyricTextDirection.directed(tr))
                            .font(.system(size: fontSize * 0.55))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 读音标在对应的字旁边:一组字一列,读音在字的上方或下方(`card.readingPosition`,「注音位置」),放不下时整组折行
    /// (同歌词管理预览的 `LyricsRubyLine`)。
    private func rubyLine(_ groups: [LyricsRubyGroup], fontSize: CGFloat) -> some View {
        let above = card.readingPosition == .above
        return WrapLayout(horizontalSpacing: fontSize * 0.12, verticalSpacing: fontSize * 0.3, rowAlignment: .leading) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .center, spacing: fontSize * 0.1) {
                    if above { rubyReading(group, fontSize: fontSize) }
                    Text(group.text)
                        .font(.system(size: fontSize, weight: .bold))
                        .foregroundStyle(.white)
                    if !above { rubyReading(group, fontSize: fontSize) }
                }
                .fixedSize()
            }
        }
    }

    private func rubyReading(_ group: LyricsRubyGroup, fontSize: CGFloat) -> some View {
        Text(group.romanization ?? " ")
            .font(.system(size: fontSize * 0.45))
            .foregroundStyle(.white.opacity(0.72))
    }

    /// 要署名的歌词:图里点不了链接,把歌词页的地址写出来。没有开关能关掉它。
    @ViewBuilder private var creditNote: some View {
        if let credit = card.credit, let page = credit.songURL {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: credit.line)
                Text(verbatim: (page.host() ?? "") + page.path())
            }
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.62))
            .padding(.bottom, 10)
        }
    }

    private var brand: some View {
        HStack(spacing: 6) {
            Spacer()
            if card.showsBrand {
                LyrimuseAppIconImage()
                    .frame(width: 22, height: 22)
                    .opacity(0.85)
                Text("Lyrimuse")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.62))
            }
        }
        .frame(height: 22)
    }

    /// 没有烘焙好的背景图层时(歌词窗口没开过、背景不是封面那一档)用封面直接模糊压暗。
    static func blurredBackground(_ artwork: NSImage, size: CGSize) -> NSImage? {
        guard let tiff = artwork.tiffRepresentation, let ci = CIImage(data: tiff) else { return nil }
        let scale = max(size.width / ci.extent.width, size.height / ci.extent.height) * 1.3
        let blurred = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale)).clampedToExtent()
            .applyingGaussianBlur(sigma: 45)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.3, kCIInputBrightnessKey: -0.08])
        let crop = CGRect(x: (ci.extent.width * scale - size.width) / 2, y: (ci.extent.height * scale - size.height) / 2,
                          width: size.width, height: size.height)
        guard let cg = CIContext().createCGImage(blurred, from: crop) else { return nil }
        return NSImage(cgImage: cg, size: size)
    }
}

extension WindowBackgroundLayers {
    /// 歌词窗口背景按动画起点画成静止的一帧(几何同 `BackdropNSView`,画法见 `AMBackdrop.drawFrame`)。
    func stillImage(size: CGSize) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            AMBackdrop.drawFrame(self.baked, in: ctx, size: rect.size, time: self.startTime)
            return true
        }
    }
}
