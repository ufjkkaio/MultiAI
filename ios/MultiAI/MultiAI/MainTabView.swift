import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var subscriptionManager: SubscriptionManager
    @EnvironmentObject var themeManager: ThemeManager
    @State private var showSideMenu = false
    @State private var showPaywall = false
    @State private var chatPath: [Room] = []
    @State private var showSearchSheet = false
    @State private var roomForFullScreen: Room?
    @State private var listRefreshTrigger = 0
    @State private var showSubscriberUpdateNotice = false
    @State private var didScheduleSubscriberUpdateNotice = false
    private static let subscriberUpdateNoticeKey = "didShowSubscriberUpdateNotice_1_1_no_email"
    private static let subscriberUpdateNoticeDelayNs: UInt64 = 20_000_000_000

    private var palette: AppTheme.Palette { themeManager.palette }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        contentWithOptionalBanner
            .fullScreenCover(item: $roomForFullScreen) { room in
                NavigationStack {
                    ChatView(roomId: room.id, roomName: room.name, initialProviders: room.effectiveProviders, initialModels: room.selectedModels ?? [:], onRoomUpdated: { })
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(String(localized: "common.close")) {
                                    roomForFullScreen = nil
                                    listRefreshTrigger += 1
                                }
                                .font(AppTheme.headlineFont)
                                .foregroundStyle(palette.accent)
                            }
                        }
                }
                .environmentObject(appState)
                .environmentObject(subscriptionManager)
                .environmentObject(themeManager)
            }
            .sheet(isPresented: $showSideMenu) {
                SideMenuView(onSubscriptionTap: {
                    showPaywall = true
                })
                .environmentObject(appState)
                .environmentObject(subscriptionManager)
            }
            .sheet(isPresented: $showPaywall) {
                SubscriptionPaywallView()
                    .environmentObject(subscriptionManager)
            }
            .onAppear {
                Task { await subscriptionManager.refreshSubscriptionStatus() }
                scheduleSubscriberUpdateNoticeIfNeeded()
            }
            .alert(String(localized: "notice.subscriber_update_title"), isPresented: $showSubscriberUpdateNotice) {
                Button(String(localized: "notice.subscriber_update_mail")) {
                    if let url = URL(string: "mailto:info@freewall-app.com") {
                        UIApplication.shared.open(url)
                    }
                }
                Button(String(localized: "common.close"), role: .cancel) {}
            } message: {
                Text(String(localized: "notice.subscriber_update_message"))
            }
            .onChange(of: appState.authToken) { _, token in
                guard token != nil else { return }
                // ゲスト -> ログインなど、authToken が入れ替わったタイミングで
                // 残り無料数とルーム一覧を必ず再取得する
                Task {
                    await subscriptionManager.refreshSubscriptionStatus()
                    listRefreshTrigger += 1
                }
            }
            .onChange(of: appState.isGuestMode) { _, isGuest in
                // authToken が同じ値に見えても、ゲスト->ログイン の状態遷移では確実に更新したい
                guard !isGuest else { return }
                Task {
                    await subscriptionManager.refreshSubscriptionStatus()
                    listRefreshTrigger += 1
                }
            }
            .onChange(of: appState.sessionRefreshToken) { _, _ in
                // ログイン成功直後の state 取りこぼしに備える
                Task {
                    await subscriptionManager.refreshSubscriptionStatus()
                    listRefreshTrigger += 1
                }
            }
    }

    @ViewBuilder
    private var contentWithOptionalBanner: some View {
        #if os(iOS)
        VStack(spacing: 0) {
            navigationStackContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !subscriptionManager.adFree {
                AdMobBannerView()
            }
        }
        #else
        navigationStackContent
        #endif
    }

    private var navigationStackContent: some View {
        NavigationStack(path: $chatPath) {
            ZStack {
                ChatRoomListView(onOpenMenu: { showSideMenu = true }, path: $chatPath, showSearchSheet: $showSearchSheet, roomForFullScreen: $roomForFullScreen, isPad: isPad, listRefreshTrigger: listRefreshTrigger)
                    // guest/login の切替で ChatRoomListView を作り直し、古い rooms state が残らないようにする
                    .id(appState.isGuestMode ? "guest" : "login")
                    .navigationTitle(String(localized: "chat.tab_title"))
                    .navigationBarTitleDisplayMode(.large)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                showSideMenu = true
                            } label: {
                                ToolbarIconLabel(systemName: "line.3.horizontal", palette: palette)
                            }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            HStack(spacing: 8) {
                                Button {
                                    showSearchSheet = true
                                } label: {
                                    ToolbarIconLabel(systemName: "magnifyingglass", palette: palette)
                                }
                                Button {
                                    showPaywall = true
                                } label: {
                                    ToolbarIconLabel(systemName: "crown.fill", palette: palette, tint: palette.accentSecondary)
                                }
                            }
                        }
                    }
                    .toolbarBackground(palette.background, for: .navigationBar)
                    .toolbarBackground(.visible, for: .navigationBar)
            }
            .background(palette.background)
        }
    }

    /// 更新後の画面が出てから少し待ち、旧サブスク利用者への案内を一度だけ出す。
    private func scheduleSubscriberUpdateNoticeIfNeeded() {
        guard !didScheduleSubscriberUpdateNotice else { return }
        didScheduleSubscriberUpdateNotice = true
        guard !UserDefaults.standard.bool(forKey: Self.subscriberUpdateNoticeKey) else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.subscriberUpdateNoticeDelayNs)
            guard !UserDefaults.standard.bool(forKey: Self.subscriberUpdateNoticeKey) else { return }
            UserDefaults.standard.set(true, forKey: Self.subscriberUpdateNoticeKey)
            showSubscriberUpdateNotice = true
        }
    }
}
