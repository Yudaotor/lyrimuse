import AppKit

/// 状态栏按钮右上角的小圆点:下好的更新放满一天还没装,或者没开自动下载时查到了新版本(`SoftwareUpdateBadge.reminderDue`,
/// 15 章决策 137、139)。
/// 独立一层贴在按钮上,图标、歌词、封面几种画法都不用管它;不接鼠标事件,点击照样落到按钮。
final class MenuBarUpdateDot: NSView {
    static let diameter: CGFloat = 6
    /// 离按钮上边、右边的距离。
    private static let inset: CGFloat = 1.5

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.systemRed.cgColor
        layer?.cornerRadius = Self.diameter / 2
        isHidden = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 摆到 `button` 右上角,按钮变宽变窄时跟着右上角走。
    func attach(to button: NSView) {
        removeFromSuperview()
        let size = Self.diameter
        let bounds = button.bounds
        let y = button.isFlipped ? Self.inset : bounds.height - size - Self.inset
        frame = NSRect(x: bounds.width - size - Self.inset, y: y, width: size, height: size)
        autoresizingMask = button.isFlipped ? [.minXMargin, .maxYMargin] : [.minXMargin, .minYMargin]
        button.addSubview(self)
    }
}
