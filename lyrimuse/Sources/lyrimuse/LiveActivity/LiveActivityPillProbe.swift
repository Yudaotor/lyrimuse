import AppKit
import ApplicationServices
import LyrimuseCore

/// 本 App 的胶囊此刻在不在菜单栏上,只给 `debug/state` 用。
///
/// 系统收下了内容不等于画得出来:取不到扩展的内容时格子建了、里面是空的,胶囊不露面(见 20 章决策 13)。
/// 胶囊归 MenuBarAgent,第三方 App 的标识都是同一个前缀,再按名字认是不是自己的;同名的另一份副本分不开。
enum LiveActivityPillProbe {
    /// 胶囊的位置和大小,没有时是空数组;没有辅助功能权限、读不到时 nil。
    static func read() -> [CGRect]? {
        let name = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName")) as? String
        guard let name, AccessibilityAccess.allows("com.apple.MenuBarAgent"),
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier
        else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let bar = value(app, kAXExtrasMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let items = value(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        return items.compactMap { item in
            guard value(item, kAXSubroleAttribute) as? String == "AXLiveActivity",
                  (value(item, kAXIdentifierAttribute) as? String)?.hasPrefix("live-activity-pill-com.apple.chrono") == true,
                  [kAXTitleAttribute, kAXDescriptionAttribute].contains(where: { (value(item, $0) as? String)?.contains(name) == true }),
                  let position = value(item, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
                  let size = value(item, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
            var frame = CGRect.zero
            guard AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin),
                  AXValueGetValue(size as! AXValue, .cgSize, &frame.size) else { return nil }
            return frame
        }
    }

    private static func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(element, 0.1)
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &out) == .success ? out : nil
    }
}
