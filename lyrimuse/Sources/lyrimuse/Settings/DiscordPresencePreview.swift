import AppKit
import LyrimuseCore
import SwiftUI

/// Discord 页顶上的预览,画成 Discord 桌面版深色主题的一角:右边服务器成员名单(示例好友夹着你,最后一位是作者 Yudaotor;你那一行头像、名字,
/// 下面是绿色音符加「名字下面显示」选的那一项),左边是别人点开你时从名单旁弹出的资料卡(横幅、头像、名字、用户名,「当前动态」
/// 里「正在听 应用名」、封面、歌名、歌手、专辑、进度)。尺寸、字号、颜色见 12 章决策 36;资料卡上半截按比例缩小过。内容就是此刻
/// 会发出去的那一份(`DiscordPresence.activity`);没在放歌、或者这首不会显示时用一份示例。不联网:封面用 App 手上那张,没有公网
/// 封面时跟 Discord 一样显示应用图标;头像和头像框(戴着才有)用 `DiscordAvatarStore` 已经取到的那张,横幅用头像的平均色。
/// 画面不随开关、暂停、暂时隐藏变淡,这些情况只写在下面那行说明里。设置窗口看不见时停表。
/// 带按钮时资料卡底下画出来:自己在 Discord 里看不到自己的按钮,预览是用户唯一看得到它们的地方。
struct DiscordPresencePreview: View {
    @ObservedObject private var discord = DiscordPresenceController.shared
    @ObservedObject private var avatars = DiscordAvatarStore.shared
    @ObservedObject private var settings = AppSettings.shared
    /// 图标在后台读好时跟着重画(`AppIconCache`)。
    @ObservedObject private var appIcons = AppIconCache.shared
    @Environment(\.previewHostVisible) private var previewHostVisible

    private enum Palette {
        static let window = Color(red: 0x1A / 255, green: 0x1A / 255, blue: 0x1E / 255)
        static let popout = Color(red: 0x24 / 255, green: 0x24 / 255, blue: 0x29 / 255)
        static let memberText = Color(red: 0x81 / 255, green: 0x82 / 255, blue: 0x8A / 255)
        static let headerText = Color(red: 0xFB / 255, green: 0xFB / 255, blue: 0xFB / 255)
        static let cardText = Color(red: 0xEF / 255, green: 0xEF / 255, blue: 0xF1 / 255)
        static let menuIcon = Color(red: 0xAB / 255, green: 0xAC / 255, blue: 0xB2 / 255)
        /// 资料卡里活动那一块的底色,比资料卡亮一点。
        static let card = Color(red: 0x2E / 255, green: 0x2F / 255, blue: 0x35 / 255)
        static let profileName = Color(red: 0xF2 / 255, green: 0xF3 / 255, blue: 0xF5 / 255)
        static let sectionTitle = Color(red: 0xB5 / 255, green: 0xBA / 255, blue: 0xC1 / 255)
        /// 成员名单里点开资料卡时你那一行的底色。
        static let selectedRow = Color.white.opacity(0.06)
        /// 没有头像可取色时横幅用 Discord 的蓝紫。
        static let defaultBanner = Color(red: 0x58 / 255, green: 0x65 / 255, blue: 0xF2 / 255)
        static let green = Color(red: 0x45 / 255, green: 0xA3 / 255, blue: 0x66 / 255)
        static let progressTrack = Color(red: 151 / 255, green: 151 / 255, blue: 159 / 255).opacity(0.16)
        /// 暂停小图的底色,跟传到 Discord 的那张同色。
        static let pausedBadge = Color(red: 0x4E / 255, green: 0x50 / 255, blue: 0x58 / 255)
        /// 资料卡底下按钮的底色。
        static let button = Color(red: 0x3F / 255, green: 0x41 / 255, blue: 0x47 / 255)
    }

    /// 资料卡宽 300(实测),里面活动那一块左右各让 16,正好 268。横幅实测 105、头像 80,这里缩成 60 和 64,舞台不至于太高。
    private static let popoutWidth: CGFloat = 300
    private static let popoutInset: CGFloat = 16
    private static let bannerHeight: CGFloat = 60
    private static let popoutAvatar: CGFloat = 64
    private static let popoutAvatarRing: CGFloat = 5
    /// 头像框的边长是头像的 1.2 倍、跟头像同心(Discord 的画法,Decor 的头像框素材规范写的同一个比例),见 12 章决策 58。
    private static let decorationScale: CGFloat = 1.2
    /// 资料卡最高时(活动那一块有专辑、有进度条)的高度。舞台按最高的留位置,暂停时进度条没了页面也不跳。
    /// 带按钮时每个再加 `buttonHeight + buttonSpacing`。
    private static let popoutTallestHeight: CGFloat = 300
    private static let buttonHeight: CGFloat = 32
    private static let buttonSpacing: CGFloat = 8
    /// 小图跟封面之间那一圈弹窗底色的宽度。
    private static let smallImageRing: CGFloat = 2

    private struct Model {
        let activity: DiscordActivity
        let application: DiscordPresence.Application
        /// Discord 状态里那张大图的地址(只给真在放的歌);nil = 跟 Discord 一样显示应用图标(示例那份、没有封面时)。
        let coverURL: URL?
        let progress: (elapsedMs: Int64, totalMs: Int64)?
        /// 只有开始时间时底下那一行的时长(暂停后保留的那份恒为 0)。
        let elapsed: Int64?
        let caption: String

        var activityName: String { activity.name ?? application.registeredName }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: !previewHostVisible)) { context in
            let model = makeModel(now: context.date)
            VStack(spacing: SectionPreviewMetrics.captionSpacing) {
                stage(model)
                Text(model.caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(height: SectionPreviewMetrics.captionHeight)
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityHidden(true)
    }

    private func makeModel(now: Date) -> Model {
        let playback = PlaybackCoordinator.shared
        let live = discord.previewTrack(now: now)
        let paused = live != nil && !playback.isPlayingSmoothed
        // 暂停后头 `pauseGrace` 秒 Discord 上还是暂停前发出去的那份(同 `DiscordPresence.intent`),过了才换成暂停的那份或清掉。
        let inGrace = paused && discord.pausedSince.map { now.timeIntervalSince($0) < DiscordPresence.pauseGrace } == true
        let pausedKept = paused && !inGrace && settings.discordKeepWhenPaused
        let track = live ?? sampleTrack
        var activity: DiscordActivity
        if inGrace, let sent = discord.sentActivity {
            activity = sent
        } else if pausedKept {
            activity = DiscordPresence.pausedActivity(track, statusLine: settings.discordStatusDisplay,
                                                      listeningName: settings.discordListeningName, now: now,
                                                      pausedNameFormat: L10n.t("%@（已暂停）"),
                                                      layout: discord.presenceLayout())
        } else {
            activity = DiscordPresence.activity(track, statusLine: settings.discordStatusDisplay,
                                                listeningName: settings.discordListeningName, now: now,
                                                smallImage: DiscordPresence.smallImage(for: settings.discordBadge,
                                                                                       applicationID: track.applicationID),
                                                layout: discord.presenceLayout())
        }
        // 这一份 Discord 拒收过:照它实际显示的画(补发的精简版没有封面和链接);都被拒、清掉了的照常画,说明里写这首不会显示。
        var refused = false
        if live != nil, let shown = discord.shownOnDiscord(insteadOf: activity) {
            if let shown { activity = shown } else { refused = true }
        }
        let caption: String
        if !settings.discordPresenceEnabled {
            caption = L10n.t("预览 · 已关闭，Discord 上不会显示")
        } else if let hiddenUntil = discord.hiddenUntil {
            caption = String(format: L10n.t("预览 · 已暂时隐藏，%@ 恢复"), DiscordPresenceController.restoreTimeText(hiddenUntil))
        } else if live == nil || refused {
            caption = playback.title.isEmpty ? L10n.t("预览 · 当前未播放，显示示例") : L10n.t("预览 · 当前歌曲不会显示在 Discord 上")
        } else if !playback.isPlayingSmoothed && !settings.discordKeepWhenPaused {
            caption = String(format: L10n.t("预览 · 暂停 %d 秒后从 Discord 上清除"), Int(DiscordPresence.pauseGrace))
        } else if activity.buttons?.isEmpty == false {
            caption = L10n.t("预览 · 好友所见效果，按钮仅对他人可见")
        } else {
            caption = L10n.t("预览 · 好友在 Discord 上看到的效果")
        }
        let application = DiscordPresence.application(forApplicationID: activity.applicationID)
        // 没封面、为了第三行补上的应用图标不去取,照本地的应用图标画(跟没有大图时一个样子)。
        let appIcon = DiscordPresence.iconURL(of: application)
        return Model(
            activity: activity,
            application: application,
            coverURL: live != nil
                ? activity.assets.flatMap { $0.largeImage == appIcon ? nil : URL(string: $0.largeImage) } : nil,
            progress: DiscordPresence.progress(of: activity, now: now),
            elapsed: DiscordPresence.elapsed(of: activity, now: now),
            caption: caption)
    }

    /// 示例那份给一个占位的封面地址(不会去取),好让它跟有封面的歌一样带上小图;画的时候没有封面图,显示应用图标。
    /// 歌曲页也是占位的,「在 XX 上收听」那个按钮才画得出来;有一行写当前歌词时那一行写一句示例歌词。
    private var sampleTrack: DiscordPresence.Track {
        let applicationID = DiscordPresence.applicationID(forBundleID: PlaybackPlayer.appleMusic.bundleIdentifier,
                                                          webPlatformID: nil)
        let player = DiscordPresence.Application.appleMusic.registeredName
        let songURL = URL(string: "https://lyrimuse.invalid/song")
        return DiscordPresence.Track(
            title: L10n.t("歌名"), artist: L10n.t("歌手"), album: L10n.t("专辑"),
            playerName: player,
            coverURL: URL(string: "https://lyrimuse.invalid/sample.jpg"),
            positionMs: 83_000, durationMs: 269_000,
            applicationID: applicationID,
            lyric: discord.presenceLayout().followsLyrics ? L10n.t("当前演唱的歌词") : nil,
            buttons: discord.presenceButtons(songURL: songURL, applicationID: applicationID, playerName: player))
    }

    private var userName: String {
        if case .connected(let user?) = discord.status { return user.displayName }
        return L10n.t("你")
    }

    /// 资料卡名字下面的用户名(不带 @);没连上时不写。
    private var userHandle: String? {
        if case .connected(let user?) = discord.status { return user.username }
        return nil
    }

    // MARK: - 舞台

    private func stage(_ model: Model) -> some View {
        HStack(alignment: .top, spacing: 16) {
            profilePopout(model)
                .frame(width: Self.popoutWidth)
            memberList(model)
                .frame(minWidth: 150, maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, minHeight: Self.popoutTallestHeight
                   + CGFloat(model.activity.buttons?.count ?? 0) * (Self.buttonHeight + Self.buttonSpacing),
               alignment: .top)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.window))
    }

    /// 成员名单那一栏:分组标题「在线 — 4」(实测 14pt 中粗),示例好友(变淡)夹着你,你那一行带点开资料卡时的选中底色。
    /// 最后一位是 Lyrimuse 的作者 Yudaotor,头像用作者 Discord 上那只鸭子(`yudaotorAvatar`),见 12 章决策 60。
    private func memberList(_ model: Model) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(String(format: L10n.t("在线 — %d"), 4))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Palette.memberText)
                .frame(height: 18)
                .padding(.leading, 8)
                .padding(.bottom, 4)
            friendRow(name: "Momo", tint: Color(red: 0.36, green: 0.37, blue: 0.40),
                      status: String(format: L10n.t("正在玩 %@"), "Minecraft"))
            memberRow(model)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.selectedRow))
            friendRow(name: "Ryan", tint: Color(red: 0.42, green: 0.40, blue: 0.36), status: nil)
            friendRow(name: "Yudaotor", tint: Color(red: 0.40, green: 0.40, blue: 0.42), image: Self.yudaotorAvatar, status: nil)
        }
        .lineLimit(1)
    }

    /// 作者 Discord 上的头像(那只鸭子),随 App 打包成 `YudaotorAvatar.png`,预先画成一组位图。直接 `swift build` 跑、没走
    /// build.sh 打包时取不到,退回首字母圆。
    private static let yudaotorAvatar: NSImage? = Bundle.main.path(forResource: "YudaotorAvatar", ofType: "png")
        .flatMap { NSImage(contentsOfFile: $0) }
        .map { AppIconResolver.prerendered($0) }

    /// 成员名单里你那一行:头像带在线点,名字,下面一行是绿色音符加状态文字,没有「正在听」三个字。
    private func memberRow(_ model: Model) -> some View {
        HStack(spacing: 12) {
            avatar(size: 32)
            VStack(alignment: .leading, spacing: 0) {
                Text(userName)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Palette.cardText)
                    .frame(height: 20)
                HStack(spacing: 4) {
                    Text("\u{266B}")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.green)
                    Text(DiscordPresence.statusText(of: model.activity))
                        .font(.system(size: 12, weight: .medium))
                }
                .frame(height: 16)
            }
            .foregroundStyle(Palette.memberText)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 示例好友:有头像图画头像,没有就是灰色圆写首字母;名字下面可有一行状态,整行变淡,一看就知道是陪衬。
    private func friendRow(name: String, tint: Color, image: NSImage? = nil, status: String?) -> some View {
        HStack(spacing: 12) {
            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Text(String(name.prefix(1)))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(tint)
                }
            }
            .frame(width: 32, height: 32)
            .clipShape(Circle())
            .overlay(alignment: .bottomTrailing) { onlineDot(size: 10, ring: Palette.window) }
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(.system(size: 16, weight: .medium))
                    .frame(height: 20)
                if let status {
                    Text(status)
                        .font(.system(size: 12, weight: .medium))
                        .frame(height: 16)
                }
            }
            .foregroundStyle(Palette.memberText)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(minHeight: 42)
        .opacity(0.5)
    }

    /// 点开你时弹出的资料卡:横幅(头像的平均色),压在横幅上的头像,名字、用户名,「当前动态」和活动那一块。
    private func profilePopout(_ model: Model) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(bannerColor)
                .frame(height: Self.bannerHeight)
            DiscordAvatarImage(size: Self.popoutAvatar)
                .overlay { avatarDecoration(size: Self.popoutAvatar) }
                .padding(Self.popoutAvatarRing)
                .background(Circle().fill(Palette.popout))
                .overlay(alignment: .bottomTrailing) {
                    onlineDot(size: 12, ring: Palette.popout)
                        .offset(x: -Self.popoutAvatarRing, y: -Self.popoutAvatarRing)
                }
                .padding(.leading, Self.popoutInset - Self.popoutAvatarRing)
                .padding(.top, -(Self.popoutAvatar / 2 + Self.popoutAvatarRing))
            VStack(alignment: .leading, spacing: 0) {
                Text(userName)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Palette.profileName)
                    .frame(height: 24)
                if let userHandle {
                    Text(userHandle)
                        .font(.system(size: 14))
                        .foregroundStyle(Palette.headerText)
                        .frame(height: 18)
                }
                Text(L10n.t("当前动态"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.sectionTitle)
                    .frame(height: 16)
                    .padding(.top, 12)
                    .padding(.bottom, 6)
                activityCard(model)
                buttons(model)
            }
            .lineLimit(1)
            .padding(.horizontal, Self.popoutInset)
            .padding(.top, 6)
            .padding(.bottom, 14)
        }
        .background(Palette.popout)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
    }

    private var bannerColor: Color {
        if case .connected = discord.status, let average = avatars.averageColor { return Color(nsColor: average) }
        return Palette.defaultBanner
    }

    private func onlineDot(size: CGFloat, ring: Color) -> some View {
        Circle()
            .fill(Palette.green)
            .frame(width: size, height: size)
            .overlay(Circle().stroke(ring, lineWidth: 3))
            .offset(x: 2, y: 2)
    }

    /// 资料卡里「当前动态」那一块:标题「正在听 应用名」带右上角「···」,下面是 60pt 封面和歌曲信息三行(`details` / `state` /
    /// `large_text`,各写什么按设置),在放时文字列底下一行时间和 2pt 进度条。哪一行没字就不画。封面和各行有链接时能点,
    /// 第三行跟封面共用 `large_url`,见 12 章决策 37、38、68。封面右下角压着小图(`smallImage`)。
    private func activityCard(_ model: Model) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(String(format: L10n.t("正在收听 %@"), model.activityName))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.headerText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.menuIcon)
                    .frame(width: 16, height: 16)
            }
            .frame(height: 16)
            HStack(alignment: .top, spacing: 8) {
                PreviewLink(url: Self.url(model.activity.assets?.largeURL)) { _ in
                    largeImage(model)
                        .frame(width: 60, height: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .overlay(alignment: .bottomTrailing) { smallImage(model) }
                VStack(alignment: .leading, spacing: 0) {
                    if let details = model.activity.details {
                        PreviewLink(url: Self.url(model.activity.detailsURL)) { hovered in
                            Text(details)
                                .font(.system(size: 14, weight: .semibold))
                                .underline(hovered)
                                .frame(height: 18)
                        }
                    }
                    if let state = model.activity.state {
                        PreviewLink(url: Self.url(model.activity.stateURL)) { hovered in
                            Text(state)
                                .font(.system(size: 12))
                                .underline(hovered)
                                .frame(height: 16)
                        }
                    }
                    if let third = model.activity.assets?.largeText {
                        PreviewLink(url: Self.url(model.activity.assets?.largeURL)) { hovered in
                            Text(third)
                                .font(.system(size: 12))
                                .underline(hovered)
                                .frame(height: 16)
                        }
                    }
                    if let progress = model.progress {
                        progressRow(progress)
                            .padding(.top, 4)
                    } else if let elapsed = model.elapsed {
                        elapsedRow(elapsed)
                            .padding(.top, 4)
                    }
                }
                .foregroundStyle(Palette.cardText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.card))
    }

    /// 资料卡底下的按钮:跟活动那一块一样宽,灰底白字。示例那份的链接是占位的,不能点。
    @ViewBuilder private func buttons(_ model: Model) -> some View {
        if let buttons = model.activity.buttons, !buttons.isEmpty {
            VStack(spacing: Self.buttonSpacing) {
                ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
                    PreviewLink(url: Self.url(button.url).flatMap { $0.host == "lyrimuse.invalid" ? nil : $0 }) { _ in
                        Text(button.label)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Palette.profileName)
                            .frame(maxWidth: .infinity)
                            .frame(height: Self.buttonHeight)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.button))
                    }
                }
            }
            .padding(.top, Self.buttonSpacing)
        }
    }

    // MARK: - 零件

    private func avatar(size: CGFloat) -> some View {
        DiscordAvatarImage(size: size)
            .overlay { avatarDecoration(size: size) }
            .overlay(alignment: .bottomTrailing) { onlineDot(size: size * 0.3125, ring: Palette.window) }
    }

    /// 头像框:连上、而且 Discord 上戴着头像框才画。压在头像上、在线点下面,超出头像的那一圈不裁。
    @ViewBuilder private func avatarDecoration(size: CGFloat) -> some View {
        if case .connected = discord.status, let decoration = avatars.decoration {
            Image(nsImage: decoration)
                .resizable()
                .frame(width: size * Self.decorationScale, height: size * Self.decorationScale)
                .allowsHitTesting(false)
        }
    }

    /// 画 Discord 拿到的那个地址:跟 App 里显示的不一定是同一张(视频截图、按歌名匹配到的目录图)。取不到时跟 Discord 一样
    /// 显示应用图标。
    @ViewBuilder private func largeImage(_ model: Model) -> some View {
        if let url = model.coverURL {
            CachedImage(url: url) { applicationIcon(model, size: 60) }
        } else {
            applicationIcon(model, size: 60)
        }
    }

    /// 封面右下角的小图:24pt 圆形,压出封面 4pt,外面一圈弹窗底色;有 `small_url` 时能点。指向时不出悬停文字(不发 `small_text`)。
    @ViewBuilder private func smallImage(_ model: Model) -> some View {
        if let assets = model.activity.assets, let image = assets.smallImage {
            PreviewLink(url: Self.url(assets.smallURL)) { _ in
                smallBadge(image, model)
                    .frame(width: 24, height: 24)
                    .clipShape(Circle())
                    .padding(Self.smallImageRing)
                    .background(Circle().fill(Palette.card))
            }
            .offset(x: 4 + Self.smallImageRing, y: 4 + Self.smallImageRing)
        }
    }

    /// 小图本身:暂停图标照传到 Discord 的那张画(灰底、两道白竖条);Lyrimuse 角标用 App 图标,播放器角标用那个应用的图标
    /// (`discordApplicationIcon`),都放大一点,让圆里没有图标四周的透明边。
    @ViewBuilder private func smallBadge(_ image: String, _ model: Model) -> some View {
        if image == DiscordPresence.pausedBadgeURL {
            ZStack {
                Palette.pausedBadge
                HStack(spacing: 2.7) {
                    RoundedRectangle(cornerRadius: 0.8).fill(Color.white).frame(width: 3.2, height: 9.8)
                    RoundedRectangle(cornerRadius: 0.8).fill(Color.white).frame(width: 3.2, height: 9.8)
                }
            }
        } else if image != DiscordPresence.lyrimuseBadgeURL, let icon = discordApplicationIcon(model.application) {
            Image(nsImage: icon)
                .resizable()
                .scaledToFill()
                .scaleEffect(1.22)
        } else {
            LyrimuseAppIconImage()
                .scaledToFill()
                .scaleEffect(1.22)
        }
    }

    private func applicationIcon(_ model: Model, size: CGFloat) -> some View {
        Group {
            if let icon = discordApplicationIcon(model.application) {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
            } else {
                accountIconBadge(.discord, size: size, cornerRadius: size * 0.22)
            }
        }
        .frame(width: size, height: size)
    }

    private func progressRow(_ progress: (elapsedMs: Int64, totalMs: Int64)) -> some View {
        HStack(spacing: 8) {
            Text(Self.clock(progress.elapsedMs))
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.progressTrack)
                    Capsule()
                        .fill(Palette.headerText)
                        .frame(width: geometry.size.width * CGFloat(Double(progress.elapsedMs) / Double(max(progress.totalMs, 1))))
                }
                .frame(height: 2)
                .frame(maxHeight: .infinity)
            }
            Text(Self.clock(progress.totalMs))
        }
        .font(.system(size: 12).monospacedDigit())
        .frame(height: 16)
    }

    /// 只有开始时间时那一行:绿色音符加时长,分钟不补零(0:00、2:40)。
    private func elapsedRow(_ ms: Int64) -> some View {
        let seconds = Int(max(0, ms / 1000))
        let text = seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
        return HStack(spacing: 4) {
            Text("\u{266B}")
            Text(text)
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(Palette.green)
        .frame(height: 16)
    }

    private static func url(_ string: String?) -> URL? {
        string.flatMap { URL(string: $0) }
    }

    /// Discord 的写法:分钟也补两位(00:51),过一小时带小时。
    private static func clock(_ ms: Int64) -> String {
        let seconds = Int(max(0, ms / 1000))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

/// 预览里能点的那几处:有链接时指上去出手形、`label` 拿到 true(文字据此加下划线),点了用浏览器打开;没链接时就是普通的字或图。
/// 手形压没压过记在 `cursorPushed`,移开或视图消失时弹回。
private struct PreviewLink<Label: View>: View {
    let url: URL?
    @ViewBuilder let label: (_ hovered: Bool) -> Label
    @State private var hovered = false
    @State private var cursorPushed = false

    var body: some View {
        if let url {
            label(hovered)
                .contentShape(Rectangle())
                .onTapGesture { ExternalOpener.open(url) }
                .onHover { inside in
                    hovered = inside
                    syncCursor()
                }
                .onDisappear {
                    if cursorPushed {
                        NSCursor.pop()
                        cursorPushed = false
                    }
                }
        } else {
            label(false)
        }
    }

    private func syncCursor() {
        if hovered, !cursorPushed {
            NSCursor.pointingHand.push()
            cursorPushed = true
        } else if !hovered, cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}

/// 这个 Discord 应用的图标,跟开发者后台传的同一套来路:播放器装了用它的 App 图标,没装用随包的品牌图;YouTube Music
/// 用随包的那张,Lyrimuse 用自己的图标。
@MainActor
func discordApplicationIcon(_ application: DiscordPresence.Application) -> NSImage? {
    let player: PlaybackPlayer
    switch application {
    case .lyrimuse: return AppIconCache.shared.ownIcon
    case .youtubeMusic: return WebPlatformIcon.image("youtubeMusic")
    case .appleMusic: player = .appleMusic
    case .spotify: player = .spotify
    case .qqMusic: player = .qqMusic
    case .netease: player = .netease
    case .kugou: player = .kugou
    case .soda: player = .soda
    case .kkbox: player = .kkbox
    case .amazonMusic: player = .amazonMusic
    case .reamp: player = .reamp
    case .lxMusic: player = .lxMusic
    case .vox: player = .vox
    case .pinePlayer: player = .pinePlayer
    case .foobar2000: player = .foobar2000
    case .pearDesktop: player = .pearDesktop
    case .swinsian: player = .swinsian
    case .plexamp: player = .plexamp
    case .mygoMusic: player = .mygoMusic
    case .audirvana: player = .audirvana
    case .kuwo: player = .kuwo
    case .cog: player = .cog
    case .seratoDJ: player = .seratoDJ
    case .iina: player = .iina
    case .anyListen: player = .anyListen
    case .vlc: player = .vlc
    case .ytmRs, .aeri: player = .ytmRs
    case .streetVoice: player = .streetVoiceCN
    case .bodian: player = .bodian
    case .spotube: player = .spotube
    }
    return AppIconResolver.icon(forBundleID: player.bundleIdentifier)
        ?? player.bundledIconResourceName.flatMap { AppIconResolver.icon(bundledResourceName: $0) }
}
