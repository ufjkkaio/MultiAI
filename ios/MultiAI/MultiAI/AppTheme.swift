import SwiftUI

/// アプリ全体のデザインシステム。
/// 生成り紙の地に墨の文字、苔色のアクセント。チャットの読みやすさを優先する。
enum AppTheme {
    struct Palette {
        let background: Color
        let surface: Color
        let surfaceElevated: Color
        let accent: Color
        let accentSecondary: Color
        let textPrimary: Color
        let textSecondary: Color
        let userBubble: Color
        let aiBubble: Color
        let hairline: Color
        let errorRed: Color
        let successGreen: Color

        static let light = Palette(
            background: Color(hex: "F3EFE6"),
            surface: Color(hex: "FFFCF7"),
            surfaceElevated: Color(hex: "E7E0D4"),
            accent: Color(hex: "1F6B4A"),
            accentSecondary: Color(hex: "C46B3A"),
            textPrimary: Color(hex: "1C1916"),
            textSecondary: Color(hex: "6E665C"),
            userBubble: Color(hex: "1F6B4A"),
            aiBubble: Color(hex: "FFFCF7"),
            hairline: Color(hex: "E4DCCF"),
            errorRed: Color(hex: "B42318"),
            successGreen: Color(hex: "1F6B4A")
        )

        static let dark = Palette(
            background: Color(hex: "12110F"),
            surface: Color(hex: "1E1B18"),
            surfaceElevated: Color(hex: "2C2823"),
            accent: Color(hex: "8ED4B3"),
            accentSecondary: Color(hex: "E2A36A"),
            textPrimary: Color(hex: "F6F1EA"),
            textSecondary: Color(hex: "A79E93"),
            userBubble: Color(hex: "1A5C40"),
            aiBubble: Color(hex: "24211D"),
            hairline: Color(hex: "332E28"),
            errorRed: Color(hex: "F0A097"),
            successGreen: Color(hex: "8ED4B3")
        )
    }

    static let cardRadius: CGFloat = 20
    static let controlRadius: CGFloat = 16
    static let bubbleRadius: CGFloat = 22

    static let titleFont = Font.system(.title, design: .serif).weight(.bold)
    static let headlineFont = Font.system(.headline, design: .rounded).weight(.semibold)
    static let bodyFont = Font.system(.body, design: .default)
    static let captionFont = Font.system(.caption, design: .rounded)
}

struct AppBackdrop: View {
    let palette: AppTheme.Palette

    var body: some View {
        ZStack {
            palette.background
            LinearGradient(
                colors: [palette.accent.opacity(0.14), palette.background.opacity(0)],
                startPoint: .top,
                endPoint: .center
            )
        }
        .ignoresSafeArea()
    }
}

struct ToolbarIconLabel: View {
    let systemName: String
    let palette: AppTheme.Palette
    var tint: Color?

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tint ?? palette.textPrimary)
            .frame(width: 36, height: 36)
            .background(palette.surface)
            .clipShape(Circle())
            .overlay(Circle().stroke(palette.hairline, lineWidth: 1))
    }
}

extension View {
    func appCard(palette: AppTheme.Palette, radius: CGFloat = AppTheme.cardRadius) -> some View {
        background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(palette.hairline, lineWidth: 1)
            )
    }
}

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3:
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}
