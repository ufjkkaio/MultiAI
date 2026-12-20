import SwiftUI

struct SideMenuView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var subscriptionManager: SubscriptionManager
    @EnvironmentObject var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    var onSubscriptionTap: () -> Void
    @State private var showDeleteAccountAlert = false
    @State private var deleteErrorMessage: String?
    @State private var showLoginSheet = false

    private let termsURL = URL(string: "https://ufjkkaio.github.io/MultiAI/terms-of-use.html")
    private let privacyURL = URL(string: "https://ufjkkaio.github.io/MultiAI/privacy-policy.html")

    private var palette: AppTheme.Palette { themeManager.palette }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "person.circle.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(palette.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "menu.account"))
                                .font(AppTheme.headlineFont)
                                .foregroundStyle(palette.textPrimary)
                            if let n = subscriptionManager.tokenBalance {
                                Text(String(format: String(localized: "menu.tokens_remaining"), n))
                                    .font(AppTheme.captionFont)
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                        Spacer()
                    }
                    .listRowBackground(palette.surface)
                    .listRowSeparator(.hidden)
                }

                Section(String(localized: "menu.section")) {
                    NavigationLink {
                        PersonalizeView()
                            .environmentObject(appState)
                            .environmentObject(themeManager)
                    } label: {
                        Label(String(localized: "menu.personalize"), systemImage: "person.text.rectangle")
                            .foregroundStyle(palette.textPrimary)
                    }
                    .listRowBackground(palette.surface)

                    Picker(selection: Binding(
                        get: { themeManager.style },
                        set: { themeManager.style = $0 }
                    )) {
                        ForEach(ThemeManager.Style.allCases, id: \.rawValue) { style in
                            Label(style.label, systemImage: style.icon)
                                .tag(style)
                        }
                    } label: {
                        Label(String(localized: "menu.appearance"), systemImage: "paintpalette")
                            .foregroundStyle(palette.textPrimary)
                    }
                    .listRowBackground(palette.surface)
                    .tint(palette.accent)

                    Button {
                        dismiss()
                        onSubscriptionTap()
                    } label: {
                        Label(String(localized: "menu.buy_tokens"), systemImage: "crown.fill")
                            .foregroundStyle(palette.textPrimary)
                    }
                    .listRowBackground(palette.surface)

                    NavigationLink {
                        PurchaseHistoryView()
                            .environmentObject(appState)
                            .environmentObject(themeManager)
                    } label: {
                        Label(String(localized: "menu.purchase_history"), systemImage: "clock.arrow.circlepath")
                            .foregroundStyle(palette.textPrimary)
                    }
                    .listRowBackground(palette.surface)

                    if let terms = termsURL {
                        Link(destination: terms) {
                            Label(String(localized: "menu.terms"), systemImage: "doc.text")
                                .foregroundStyle(palette.textPrimary)
                        }
                        .listRowBackground(palette.surface)
                    }
                    if let privacy = privacyURL {
                        Link(destination: privacy) {
                            Label(String(localized: "menu.privacy"), systemImage: "hand.raised")
                                .foregroundStyle(palette.textPrimary)
                        }
                        .listRowBackground(palette.surface)
                    }
                }

                Section {
                    if !appState.isGuestMode {
                        Button(role: .destructive) {
                            showDeleteAccountAlert = true
                        } label: {
                            Label(String(localized: "menu.delete_account"), systemImage: "person.crop.circle.badge.minus")
                        }
                        .listRowBackground(palette.surface)
                    }

                    if appState.isGuestMode {
                        Button {
                            showLoginSheet = true
                        } label: {
                            Label(String(localized: "menu.login"), systemImage: "person.crop.circle.badge.plus")
                        }
                        .listRowBackground(palette.surface)
                    } else {
                        Button(role: .destructive) {
                            appState.logout()
                            dismiss()
                        } label: {
                            Label(String(localized: "menu.logout"), systemImage: "rectangle.portrait.and.arrow.right")
                        }
                        .listRowBackground(palette.surface)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle(String(localized: "menu.nav_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        ToolbarIconLabel(systemName: "xmark", palette: palette)
                    }
                }
            }
            .onAppear {
                Task { await subscriptionManager.refreshSubscriptionStatus() }
            }
            .onChange(of: appState.isGuestMode) { _, isGuest in
                if isGuest {
                    showDeleteAccountAlert = false
                    deleteErrorMessage = nil
                }
                if !isGuest {
                    showLoginSheet = false
                }
            }
            .onChange(of: appState.authToken) { _, token in
                // 画面が閉じずにログインだけ完了するケースで、
                // 残り無料数（%d）が古いままになるのを防ぐ
                guard token != nil else { return }
                Task {
                    await subscriptionManager.refreshSubscriptionStatus()
                    // 反映が遅れるケースに備えて、1回だけ遅延リトライ
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    await subscriptionManager.refreshSubscriptionStatus()
                }
            }
            .alert(String(localized: "menu.delete_account_title"), isPresented: $showDeleteAccountAlert) {
                Button(String(localized: "common.cancel"), role: .cancel) {}
                Button(String(localized: "menu.delete_account_confirm"), role: .destructive) {
                    Task { await deleteAccount() }
                }
            } message: {
                Text(String(localized: "menu.delete_account_message"))
            }
            .alert(String(localized: "common.error"), isPresented: Binding(
                get: { deleteErrorMessage != nil },
                set: { if !$0 { deleteErrorMessage = nil } }
            )) {
                Button(String(localized: "common.close"), role: .cancel) {}
            } message: {
                Text(deleteErrorMessage ?? "")
            }
            .fullScreenCover(isPresented: $showLoginSheet) {
                AuthView(showsCloseButton: true)
            }
        }
    }

    private func deleteAccount() async {
        guard let token = appState.authToken else { return }
        guard let url = URL(string: APIClient.baseURL + "/user/account") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        req.allHTTPHeaderFields = APIClient.authHeader(token)

        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            guard let code = (resp as? HTTPURLResponse)?.statusCode, (200 ... 299).contains(code) else {
                deleteErrorMessage = String(localized: "error.delete_account_failed")
                return
            }
            appState.logout()
            dismiss()
        } catch {
            deleteErrorMessage = String(localized: "error.delete_account_failed")
        }
    }
}
