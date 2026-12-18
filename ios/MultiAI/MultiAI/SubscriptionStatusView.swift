import SwiftUI
import StoreKit

/// サブスクリプション契約状況を表示する画面
struct SubscriptionStatusView: View {
    @EnvironmentObject var subscriptionManager: SubscriptionManager
    @EnvironmentObject var themeManager: ThemeManager

    @State private var currentProductID: String?
    @State private var expirationDate: Date?
    @State private var isLoadingInfo = true

    private var palette: AppTheme.Palette { themeManager.palette }

    var body: some View {
        List {
            // 現在のプラン
            Section {
                HStack {
                    Label(String(localized: "subscription_status.current_plan"), systemImage: "crown.fill")
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    if isLoadingInfo {
                        ProgressView()
                            .scaleEffect(0.8)
                    } else {
                        Text(planDisplayName)
                            .foregroundStyle(palette.accent)
                            .fontWeight(.semibold)
                    }
                }
                .listRowBackground(palette.surface)

                if let date = expirationDate {
                    HStack {
                        Label(String(localized: "subscription_status.renewal_date"), systemImage: "calendar")
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Text(date, style: .date)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .listRowBackground(palette.surface)
                }

                HStack {
                    Label(String(localized: "subscription_status.status"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Text(String(localized: "subscription_status.active"))
                        .foregroundStyle(palette.successGreen)
                        .fontWeight(.medium)
                }
                .listRowBackground(palette.surface)
            }

            // 管理リンク
            Section {
                Button {
                    openSubscriptionManagement()
                } label: {
                    Label(String(localized: "subscription_status.manage"), systemImage: "gear")
                        .foregroundStyle(palette.accent)
                }
                .listRowBackground(palette.surface)
            } footer: {
                Text(String(localized: "subscription_status.manage_footer"))
                    .font(AppTheme.captionFont)
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .navigationTitle(String(localized: "subscription_status.nav_title"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadSubscriptionInfo()
        }
    }

    private var planDisplayName: String {
        guard let id = currentProductID else {
            return String(localized: "subscription_status.unknown_plan")
        }
        switch id {
        case "multiAI.MultiAI.monthly": return String(localized: "paywall.plan_1month")
        case "com.multiai.3months":     return String(localized: "paywall.plan_3months")
        case "com.multiai.6months":     return String(localized: "paywall.plan_6months")
        case "com.multiai.1year":       return String(localized: "paywall.plan_12months")
        default: return id
        }
    }

    private func loadSubscriptionInfo() async {
        isLoadingInfo = true
        if let info = await subscriptionManager.currentSubscriptionInfo() {
            currentProductID = info.productID
            expirationDate = info.expirationDate
        }
        isLoadingInfo = false
    }

    private func openSubscriptionManagement() {
        if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
            UIApplication.shared.open(url)
        }
    }
}
