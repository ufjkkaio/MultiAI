import SwiftUI
import AuthenticationServices

struct AuthView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    /// メニューや購入画面から開いたときだけ閉じられる。起動直後の必須画面では出さない。
    var showsCloseButton = false
    @State private var errorMessage: String?

    private var palette: AppTheme.Palette { themeManager.palette }

    var body: some View {
        NavigationStack {
        ZStack {
            AppBackdrop(palette: palette)

            VStack(spacing: 32) {
                Spacer()

                VStack(spacing: 16) {
                    Image("LoginIllustration")
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 148, maxHeight: 148)
                        .padding(18)
                        .background(palette.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 36, style: .continuous)
                                .stroke(palette.hairline, lineWidth: 1)
                        )

                    Text("MultiAI")
                        .font(.system(size: 40, design: .serif))
                        .fontWeight(.bold)
                        .foregroundStyle(palette.textPrimary)

                    Text(String(localized: "auth.tagline"))
                        .font(AppTheme.bodyFont)
                        .foregroundStyle(palette.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)

                    if appState.isGuestMode {
                        Text(String(localized: "auth.guest_history_warning"))
                            .font(AppTheme.captionFont)
                            .foregroundStyle(palette.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                }

                Spacer()

                VStack(spacing: 16) {
                    SignInWithAppleButton(.signIn) { request in
                        request.requestedScopes = []
                    } onCompletion: { result in
                        handleSignIn(result)
                    }
                    .signInWithAppleButtonStyle(themeManager.style == .dark ? .white : .black)
                    .frame(height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.controlRadius, style: .continuous))

                    if let msg = errorMessage {
                        Text(msg)
                            .font(AppTheme.captionFont)
                            .foregroundStyle(palette.errorRed)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                }
                .padding(.horizontal, 32)
                .padding(.bottom, 48)
            }
        }
        .toolbar {
            if showsCloseButton {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        ToolbarIconLabel(systemName: "xmark", palette: palette)
                    }
                }
            }
        }
        }
    }

    private func handleSignIn(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let auth):
            guard let credential = auth.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let identityToken = String(data: tokenData, encoding: .utf8) else {
                errorMessage = String(localized: "error.auth_failed")
                return
            }
            Task {
                await loginWithBackend(identityToken: identityToken)
            }
        case .failure(let err):
            let ns = err as NSError
            if ns.domain == ASAuthorizationError.errorDomain && ns.code == ASAuthorizationError.canceled.rawValue {
                errorMessage = nil
                return
            }
            errorMessage = String(localized: "error.login_failed")
        }
    }

    private func loginWithBackend(identityToken: String) async {
        guard let url = URL(string: APIClient.baseURL + "/auth/apple") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONEncoder().encode(["identityToken": identityToken])

        let guestToken = appState.isGuestMode ? appState.authToken : nil
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let res = try JSONDecoder().decode(AuthResponse.self, from: data)
            if let guestToken {
                await discardGuestChats(token: guestToken)
            }
            await MainActor.run {
                appState.applySession(res, isGuest: false)
                // guest->login の直後に freeRemaining / rooms 更新が取りこぼされるケースへの保険
                appState.sessionRefreshToken += 1
                errorMessage = nil
            }
        } catch {
            await MainActor.run {
                errorMessage = String(localized: "error.login_failed")
            }
        }
    }

    /// ログイン前のゲスト会話を消す。失敗してもログイン自体は続ける。
    private func discardGuestChats(token: String) async {
        guard let url = URL(string: APIClient.baseURL + "/user/guest-chats") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        req.allHTTPHeaderFields = APIClient.authHeader(token)
        _ = try? await URLSession.shared.data(for: req)
    }
}

struct AuthResponse: Codable {
    let token: String
    let userId: String
    let refreshToken: String?
}
