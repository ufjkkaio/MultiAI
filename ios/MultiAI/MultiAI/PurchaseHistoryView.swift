import SwiftUI

struct PurchaseHistoryView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager
    @State private var purchases: [TokenPurchase] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    private var palette: AppTheme.Palette { themeManager.palette }

    var body: some View {
        List {
            if appState.isGuestMode {
                Text(String(localized: "history.guest"))
                    .font(AppTheme.bodyFont)
                    .foregroundStyle(palette.textSecondary)
                    .listRowBackground(palette.surface)
            } else if isLoading {
                ProgressView()
                    .listRowBackground(palette.surface)
            } else if let errorMessage {
                Text(errorMessage)
                    .font(AppTheme.bodyFont)
                    .foregroundStyle(palette.errorRed)
                    .listRowBackground(palette.surface)
            } else if purchases.isEmpty {
                Text(String(localized: "history.empty"))
                    .font(AppTheme.bodyFont)
                    .foregroundStyle(palette.textSecondary)
                    .listRowBackground(palette.surface)
            } else {
                ForEach(purchases) { purchase in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title(for: purchase))
                            .font(AppTheme.headlineFont)
                            .foregroundStyle(palette.textPrimary)
                        Text(String(format: String(localized: "history.tokens_added"), purchase.displayTokens.formatted(.number.grouping(.automatic))))
                            .font(AppTheme.captionFont)
                            .foregroundStyle(palette.textSecondary)
                        Text(formattedDate(purchase.createdAt))
                            .font(AppTheme.captionFont)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .listRowBackground(palette.surface)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .navigationTitle(String(localized: "history.nav_title"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadPurchases()
        }
    }

    private func title(for purchase: TokenPurchase) -> String {
        if purchase.productId == "multiAI.adfree" {
            return String(localized: "history.adfree")
        }
        return String(localized: "history.token_pack")
    }

    private func formattedDate(_ raw: String?) -> String {
        guard let raw, let date = parseDate(raw) else { return raw ?? "" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func parseDate(_ raw: String) -> Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: raw) { return date }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: raw)
    }

    private func loadPurchases() async {
        guard !appState.isGuestMode else {
            isLoading = false
            return
        }
        guard let token = appState.authToken else {
            isLoading = false
            errorMessage = String(localized: "history.load_failed")
            return
        }
        guard let url = URL(string: APIClient.baseURL + "/subscription/purchases") else { return }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.allHTTPHeaderFields = APIClient.authHeader(token, deviceId: appState.currentDeviceId())
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                errorMessage = String(localized: "history.load_failed")
                isLoading = false
                return
            }
            let decoded = try JSONDecoder().decode(PurchaseHistoryResponse.self, from: data)
            purchases = decoded.purchases
            errorMessage = nil
        } catch {
            errorMessage = String(localized: "history.load_failed")
        }
        isLoading = false
    }
}

private struct PurchaseHistoryResponse: Codable {
    let purchases: [TokenPurchase]
}

private struct TokenPurchase: Codable, Identifiable {
    let transactionId: String
    let productId: String
    let displayTokens: Int
    let createdAt: String?
    var id: String { transactionId }
}
