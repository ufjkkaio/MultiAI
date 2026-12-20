import SwiftUI
import StoreKit

struct SubscriptionPaywallView: View {
    @EnvironmentObject var subscriptionManager: SubscriptionManager
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss

    @State private var showAuthForPurchase = false
    @State private var pendingProduct: Product?
    @State private var usageProviders: [ChatProvider] = ChatProvider.fallback

    private var palette: AppTheme.Palette { themeManager.palette }

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackdrop(palette: palette)
                ScrollView {
                    VStack(spacing: 20) {
                        Text(String(localized: "paywall.title"))
                            .font(AppTheme.titleFont)
                            .foregroundStyle(palette.textPrimary)
                        Text(String(localized: "paywall.subtitle"))
                            .font(AppTheme.bodyFont)
                            .foregroundStyle(palette.textSecondary)
                            .multilineTextAlignment(.center)
                        Text(String(localized: "paywall.balance_note"))
                            .font(AppTheme.captionFont)
                            .foregroundStyle(palette.textSecondary)
                            .multilineTextAlignment(.center)

                        if subscriptionManager.isLoading && subscriptionManager.products.isEmpty {
                            ProgressView()
                        } else {
                            if let adPack = adFreePack, !subscriptionManager.adFree {
                                TokenAdFreeCard(
                                    pack: adPack,
                                    price: priceText(for: adPack),
                                    usage: usageText(for: adPack.displayTokens),
                                    palette: palette,
                                    onBuy: { buyPack(adPack) },
                                    onRestore: { Task { await subscriptionManager.restore() } }
                                )
                            }
                            ForEach(orderedPacks) { pack in
                                Button {
                                    buyPack(pack)
                                } label: {
                                    TokenPlanCard(
                                        pack: pack,
                                        price: priceText(for: pack),
                                        usage: usageText(for: pack.displayTokens),
                                        palette: palette
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        if let error = subscriptionManager.errorMessage, !subscriptionManager.products.isEmpty {
                            Text(error)
                                .font(AppTheme.captionFont)
                                .foregroundStyle(palette.errorRed)
                        }
                    }
                    .padding(24)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        ToolbarIconLabel(systemName: "xmark", palette: palette)
                    }
                }
            }
            .task {
                await subscriptionManager.loadProducts()
                await loadUsageProviders()
            }
            .fullScreenCover(isPresented: $showAuthForPurchase, onDismiss: {
                if appState.isGuestMode {
                    pendingProduct = nil
                }
            }) {
                AuthView(showsCloseButton: true)
            }
            .onChange(of: appState.isGuestMode) { _, isGuest in
                if !isGuest, let product = pendingProduct {
                    pendingProduct = nil
                    showAuthForPurchase = false
                    Task { await subscriptionManager.purchaseProduct(product) }
                }
            }
        }
    }

    private var orderedPacks: [TokenPack] {
        let source = subscriptionManager.packs.isEmpty ? TokenPack.fallback : subscriptionManager.packs
        return source.filter { !$0.adFree }.sorted { $0.displayTokens < $1.displayTokens }
    }

    private var adFreePack: TokenPack? {
        let source = subscriptionManager.packs.isEmpty ? TokenPack.fallback : subscriptionManager.packs
        return source.first { $0.adFree }
    }

    private func priceText(for pack: TokenPack) -> String {
        if let product = subscriptionManager.products.first(where: { $0.id == pack.productId }),
           let price = subscriptionManager.displayPrice(for: product) {
            return price
        }
        switch pack.productId {
        case "multiAI.tokens.1500": return "¥1,500"
        case "multiAI.tokens.3000": return "¥3,000"
        case "multiAI.token.5000": return "¥5,000"
        case "multiAI.adfree": return "¥600"
        default: return "¥500"
        }
    }

    private func usageText(for tokens: Int) -> String {
        let free = usageProviders.flatMap(\.models).filter { !$0.paidOnly && $0.tokens > 0 }
        guard let cheapest = free.min(by: { $0.tokens < $1.tokens }),
              let dearest = free.max(by: { $0.tokens < $1.tokens }) else { return "" }
        let models = cheapest.id == dearest.id ? [cheapest] : [cheapest, dearest]
        return models.map { model in
            let count = (tokens / model.tokens).formatted(.number.grouping(.automatic))
            return String(format: String(localized: "paywall.model_uses"), model.name, count)
        }.joined(separator: "\n")
    }

    private func loadUsageProviders() async {
        guard let token = appState.authToken,
              let url = URL(string: APIClient.baseURL + "/chat/providers") else { return }
        var req = URLRequest(url: url)
        req.allHTTPHeaderFields = APIClient.authHeader(token, deviceId: appState.currentDeviceId())
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONDecoder().decode([ChatProvider].self, from: data),
              !list.isEmpty else { return }
        usageProviders = list
    }

    private func buyPack(_ pack: TokenPack) {
        guard let product = subscriptionManager.products.first(where: { $0.id == pack.productId }) else { return }
        buy(product)
    }

    private func buy(_ product: Product) {
        if appState.isGuestMode {
            pendingProduct = product
            showAuthForPurchase = true
            return
        }
        Task { await subscriptionManager.purchaseProduct(product) }
    }

}

private struct TokenPlanCard: View {
    let pack: TokenPack
    let price: String
    let usage: String
    let palette: AppTheme.Palette

    private var recommended: Bool { pack.productId == "multiAI.tokens.3000" }
    private var bestValue: Bool { pack.productId == "multiAI.token.5000" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    if let badge = badgeText {
                        Text(badge)
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(palette.background)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(bestValue ? palette.accentSecondary : palette.accent)
                            .clipShape(Capsule())
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(pack.displayTokens.formatted(.number.grouping(.automatic)))
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .foregroundStyle(palette.textPrimary)
                        Text(String(localized: "paywall.tokens_unit"))
                            .font(AppTheme.headlineFont)
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                Spacer(minLength: 8)
                Text(price)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(priceForeground)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(priceBackground)
                    .clipShape(Capsule())
            }

            Text(usage)
                .font(AppTheme.captionFont)
                .foregroundStyle(palette.textSecondary)

            Text(pack.bonusPercent > 0
                 ? String(format: String(localized: "paywall.save_percent"), pack.bonusPercent)
                 : String(localized: "paywall.base_price"))
                .font(AppTheme.captionFont)
                .foregroundStyle(pack.bonusPercent > 0 ? palette.accent : palette.textSecondary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(recommended ? palette.accent.opacity(0.10) : (bestValue ? palette.accentSecondary.opacity(0.12) : palette.surface))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(recommended ? palette.accent : (bestValue ? palette.accentSecondary : palette.hairline), lineWidth: recommended ? 2 : 1)
        )
    }

    private var badgeText: String? {
        if recommended { return String(localized: "paywall.badge.recommended") }
        if bestValue { return String(localized: "paywall.badge.best_value") }
        return nil
    }

    private var priceForeground: Color {
        (recommended || bestValue) ? palette.background : palette.textPrimary
    }

    private var priceBackground: Color {
        if recommended { return palette.accent }
        if bestValue { return palette.accentSecondary }
        return palette.surfaceElevated
    }
}

private struct TokenAdFreeCard: View {
    let pack: TokenPack
    let price: String
    let usage: String
    let palette: AppTheme.Palette
    let onBuy: () -> Void
    let onRestore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: onBuy) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(String(localized: "paywall.first_time"))
                            .font(AppTheme.captionFont)
                            .foregroundStyle(palette.accent)
                        Text(String(localized: "paywall.adfree_title"))
                            .font(.system(size: 20, weight: .bold, design: .serif))
                            .foregroundStyle(palette.textPrimary)
                        Text(String(format: String(localized: "paywall.adfree_tokens"), pack.displayTokens.formatted(.number.grouping(.automatic))))
                            .font(.system(size: 20, weight: .bold, design: .serif))
                            .foregroundStyle(palette.textPrimary)
                        Text(usage)
                            .font(AppTheme.captionFont)
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Text(price)
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(palette.surfaceElevated)
                        .clipShape(Capsule())
                }
            }
            .buttonStyle(.plain)
            Button(String(localized: "paywall.restore"), action: onRestore)
                .font(AppTheme.captionFont)
                .foregroundStyle(palette.accent)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(palette.hairline, lineWidth: 1)
        )
    }
}
