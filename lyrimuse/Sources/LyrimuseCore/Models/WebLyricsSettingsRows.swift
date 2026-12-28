import Foundation

/// 网页歌词、OBS 两组设置里跟着服务走的几行出不出现:没开时地址打不开,不摆出来给人拷;开着却没起来时只留地址(看得到
/// 是哪个端口)和错误那一行(19 章决策 52)。歌名卡、局域网开关、远程控制、端口不归这里管,没开也能先设好。
public struct WebLyricsSettingsRows: Equatable, Sendable {
    /// 地址那一行写真地址、带打开按钮;false 时写「开启后可用」。
    public let showsAddress: Bool
    /// 地址旁的拷贝:服务开着、没有起不来。
    public let offersCopy: Bool
    /// 局域网链接、二维码、防火墙提示、重置密钥。
    public let showsRemoteAccess: Bool

    /// `failed`:开着但没起来(端口被占用、跟另一个服务撞了、别的错误)。正在启动不算,免得一打开开关就闪一下。
    public init(enabled: Bool, failed: Bool, allowsLAN: Bool) {
        showsAddress = enabled
        offersCopy = enabled && !failed
        showsRemoteAccess = offersCopy && allowsLAN
    }

    /// 二维码单独成一组(编辑台浮层里,有链接可扫时);别处夹在链接那几行中间。
    public func separatesQRCode(inPopover: Bool, hasLink: Bool) -> Bool {
        showsRemoteAccess && inPopover && hasLink
    }
}
