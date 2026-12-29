import LyrimuseCore
import SwiftUI

// 设置行里的控件怎么让读屏念出名字:标题写在行的左边、控件自己不带字,行把标题放进环境值,共用控件从那里取(14 章决策 401)。
// 名字就是屏幕上那个标题,不另写文案。

private struct SettingsControlNameKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// 这一行 / 这一格的标题。行外为 nil。
    var settingsControlName: String? {
        get { self[SettingsControlNameKey.self] }
        set { self[SettingsControlNameKey.self] = newValue }
    }
}

extension View {
    /// 这一行里没带字的控件都叫 `title`。空标题不改外面那层给的名字。
    @ViewBuilder func settingsControlName(_ title: String?) -> some View {
        if let title, !title.isEmpty {
            environment(\.settingsControlName, title)
        } else {
            self
        }
    }

    /// 没带字的控件报名字:调用处给了 `name` 用它,没给用所在那一行的标题。
    func namedForAccessibility(_ name: String? = nil) -> some View {
        modifier(SettingsControlNameLabel(name: name))
    }

    /// 按钮上写着当前值的下拉:在带标题的行里名字是那一行的标题、当前值当值念。不在行里原样,只念当前值。
    func namedValueForAccessibility(_ value: String) -> some View {
        modifier(SettingsControlNameValue(value: value))
    }

    /// 一排按钮拼的几选一:在带标题的行里合成一组,组名是那一行的标题,每一档照旧各念各的。不在行里原样。
    func namedGroupForAccessibility() -> some View {
        modifier(SettingsControlNameGroup())
    }

    /// 只有图标的按钮:悬停提示和读屏的名字是同一句。只写 `.help` 的话读屏念的是符号的描述(「减号」「移除」)。
    func iconButtonName(_ name: String) -> some View {
        help(name).accessibilityLabel(name)
    }
}

private struct SettingsControlNameLabel: ViewModifier {
    let name: String?
    @Environment(\.settingsControlName) private var rowName

    func body(content: Content) -> some View {
        if let label = name ?? rowName, !label.isEmpty {
            content.accessibilityLabel(label)
        } else {
            content
        }
    }
}

private struct SettingsControlNameValue: ViewModifier {
    let value: String
    @Environment(\.settingsControlName) private var rowName

    func body(content: Content) -> some View {
        if let rowName, !rowName.isEmpty {
            content.accessibilityLabel(rowName).accessibilityValue(value)
        } else {
            content
        }
    }
}

private struct SettingsControlNameGroup: ViewModifier {
    @Environment(\.settingsControlName) private var rowName

    func body(content: Content) -> some View {
        if let rowName, !rowName.isEmpty {
            content.accessibilityElement(children: .contain).accessibilityLabel(rowName)
        } else {
            content
        }
    }
}

/// 不带字的开关,替代空标题的 `Toggle`:名字取所在那一行的标题,不在行里的传 `name`。样式、尺寸照旧在外面挂。
struct SettingsSwitch: View {
    var name: String?
    let isOn: Binding<Bool>

    init(_ name: String? = nil, isOn: Binding<Bool>) {
        self.name = name
        self.isOn = isOn
    }

    var body: some View {
        Toggle("", isOn: isOn).namedForAccessibility(name)
    }
}
