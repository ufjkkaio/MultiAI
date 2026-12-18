import SwiftUI
#if os(iOS)
import GoogleMobileAds
import AppTrackingTransparency
#endif

@main
struct MultiAIAppApp: App {
    @StateObject private var appState = AppState()
    @StateObject private var subscriptionManager: SubscriptionManager
    @StateObject private var themeManager = ThemeManager()

    init() {
        let state = AppState()
        _appState = StateObject(wrappedValue: state)
        _subscriptionManager = StateObject(wrappedValue: SubscriptionManager(appState: state))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
                .environmentObject(subscriptionManager)
                .environmentObject(themeManager)
                .preferredColorScheme(themeManager.style == .dark ? .dark : .light)
                #if os(iOS)
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    requestTrackingIfNeeded()
                }
                #endif
        }
    }

    #if os(iOS)
    /// ATT ダイアログを表示し、完了後に AdMob を初期化する
    private func requestTrackingIfNeeded() {
        ATTrackingManager.requestTrackingAuthorization { _ in
            GADMobileAds.sharedInstance().start(completionHandler: nil)
        }
    }
    #endif
}
