import SwiftUI
import Combine

/// カラーデザイン（ライト / ダーク）を管理
final class ThemeManager: ObservableObject {
    enum Style: String, CaseIterable {
        case light
        case dark

        var label: String {
            switch self {
            case .light: return String(localized: "theme.light")
            case .dark: return String(localized: "theme.dark")
            }
        }

        var icon: String {
            switch self {
            case .light: return "sun.max.fill"
            case .dark: return "moon.fill"
            }
        }
    }

    @Published var style: Style {
        didSet {
            UserDefaults.standard.set(style.rawValue, forKey: "appColorScheme")
        }
    }

    var palette: AppTheme.Palette {
        style == .light ? .light : .dark
    }

    init() {
        let raw = UserDefaults.standard.string(forKey: "appColorScheme") ?? Style.light.rawValue
        self.style = Style(rawValue: raw) ?? .light
    }
}
