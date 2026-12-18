import SwiftUI

struct AgreementView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager
    @State private var agreed = false

    private let termsURL = URL(string: "https://ufjkkaio.github.io/MultiAI/terms-of-use.html")
    private let privacyURL = URL(string: "https://ufjkkaio.github.io/MultiAI/privacy-policy.html")

    private var palette: AppTheme.Palette { themeManager.palette }

    var body: some View {
        ZStack {
            AppBackdrop(palette: palette)

            ScrollView {
                VStack(spacing: 28) {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .frame(width: 72, height: 72)
                            .background(palette.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .stroke(palette.hairline, lineWidth: 1)
                            )

                        Text(String(localized: "agreement.title"))
                            .font(AppTheme.titleFont)
                            .foregroundStyle(palette.textPrimary)
                            .multilineTextAlignment(.center)

                        Text(String(localized: "agreement.subtitle"))
                            .font(AppTheme.bodyFont)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .padding(.top, 40)

                    VStack(spacing: 12) {
                        if let terms = termsURL {
                            Link(destination: terms) {
                                HStack {
                                    Image(systemName: "doc.text")
                                    Text(String(localized: "agreement.terms"))
                                        .font(AppTheme.headlineFont)
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption)
                                }
                                .foregroundStyle(palette.textPrimary)
                                .padding()
                                .appCard(palette: palette, radius: AppTheme.controlRadius)
                            }
                        }
                        if let privacy = privacyURL {
                            Link(destination: privacy) {
                                HStack {
                                    Image(systemName: "hand.raised")
                                    Text(String(localized: "agreement.privacy"))
                                        .font(AppTheme.headlineFont)
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption)
                                }
                                .foregroundStyle(palette.textPrimary)
                                .padding()
                                .appCard(palette: palette, radius: AppTheme.controlRadius)
                            }
                        }
                    }
                    .padding(.horizontal, 24)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(String(localized: "agreement.third_party_disclosure"))
                            .font(AppTheme.bodyFont)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .appCard(palette: palette, radius: AppTheme.controlRadius)
                    .padding(.horizontal, 24)

                    HStack(alignment: .top, spacing: 14) {
                        Toggle("", isOn: $agreed)
                            .labelsHidden()
                            .tint(palette.accent)

                        Text(String(localized: "agreement.agree_label"))
                            .font(AppTheme.bodyFont)
                            .foregroundStyle(palette.textPrimary)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)

                    Button {
                        appState.isAgreed = true
                    } label: {
                        Text(String(localized: "agreement.continue_btn"))
                            .font(AppTheme.headlineFont)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(agreed ? palette.accent : palette.surfaceElevated)
                            .foregroundStyle(agreed ? palette.background : palette.textSecondary)
                            .clipShape(RoundedRectangle(cornerRadius: AppTheme.controlRadius, style: .continuous))
                    }
                    .disabled(!agreed)
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 40)
                }
            }
        }
    }
}
