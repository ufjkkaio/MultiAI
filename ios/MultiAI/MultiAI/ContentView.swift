import SwiftUI

struct ContentView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager

    private var palette: AppTheme.Palette { themeManager.palette }
    
    var body: some View {
        Group {
            if !appState.isAgreed {
                AgreementView()
            } else if appState.requiresSignIn {
                AuthView()
            } else if appState.authToken == nil {
                if appState.guestBootstrapError != nil {
                    // ゲストセッションの発行に失敗した場合のみ、手動ログインを許可する
                    AuthView()
                } else {
                    ProgressView()
                        .tint(palette.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(AppBackdrop(palette: palette))
                }
            } else {
                MainTabView()
            }
        }
        .task(id: appState.isAgreed) {
            if appState.isAgreed {
                await appState.ensureValidSession()
            }
        }
        .onChange(of: appState.authToken) { _, token in
            // logout などで authToken が nil になった場合に、ゲスト再生成を確実に走らせる
            guard appState.isAgreed, token == nil, !appState.requiresSignIn else { return }
            Task { await appState.bootstrapGuestIfNeeded() }
        }
    }
}
