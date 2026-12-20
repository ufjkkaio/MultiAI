import Foundation
import Combine
import StoreKit

/// App Store Connect で作る消耗型トークンの Product ID。
private let tokenProductIds = [
    "multiAI.tokens.500",
    "multiAI.tokens.1500",
    "multiAI.tokens.3000",
    "multiAI.token.5000",
    "multiAI.adfree"
]

/// サブスクリプション状態を取得し、バックエンドと同期する。
/// StoreKit 2 で購入・復元し、currentEntitlements で isActive を判定する。
@MainActor
final class SubscriptionManager: ObservableObject {
    @Published var isActive: Bool = false
    @Published var freeRemaining: Int? = nil
    @Published var tokenBalance: Int? = nil
    @Published var adFree: Bool = false
    @Published var packs: [TokenPack] = TokenPack.fallback
    @Published var products: [Product] = []
    @Published var storefrontCountryCode: String?
    @Published var isLoading = false
    @Published var errorMessage: String?
    
    private let appState: AppState
    private var transactionListenerTask: Task<Void, Never>?
    private var storefrontListenerTask: Task<Void, Never>?
    /// 最新の /subscription/status だけ反映（ゲスト->ログインの順序逆転対策）
    private var subscriptionFetchGeneration = 0
    
    init(appState: AppState) {
        self.appState = appState
        startTransactionListenerIfNeeded()
        startStorefrontListenerIfNeeded()
    }
    
    /// 購入の取りこぼしを防ぐため、起動時に Transaction.updates をリッスンする。
    private func startTransactionListenerIfNeeded() {
        guard transactionListenerTask == nil else { return }
        transactionListenerTask = Task { @MainActor in
            for await result in Transaction.updates {
                if case .verified(let tx) = result, tokenProductIds.contains(tx.productID) {
                    await creditPurchase(tx, signedTransaction: result.jwsRepresentation)
                }
            }
        }
    }
    
    /// 起動時・ログイン後に呼ぶ。StoreKit の権利を確認しバックエンドと同期する。
    func refreshSubscriptionStatus() async {
        await finishUncreditedPurchases()
        await loadProducts()
        await syncWithBackend()
    }

    /// サーバーへ届く前にアプリが閉じた購入を、もう一度加算する。
    private func finishUncreditedPurchases() async {
        for await result in Transaction.unfinished {
            if case .verified(let tx) = result, tokenProductIds.contains(tx.productID) {
                await creditPurchase(tx, signedTransaction: result.jwsRepresentation)
            }
        }
    }
    
    func syncWithBackend() async {
        guard let token = appState.authToken else { return }
        guard let url = URL(string: APIClient.baseURL + "/subscription/status") else { return }
        var req = URLRequest(url: url)
        req.allHTTPHeaderFields = APIClient.authHeader(token, deviceId: appState.currentDeviceId())
        // Authorization が変わる（ゲスト->ログイン等）のでキャッシュを確実に無効化
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        subscriptionFetchGeneration += 1
        let fetchGen = subscriptionFetchGeneration
        
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let res = try JSONDecoder().decode(SubscriptionStatusResponse.self, from: data)
            // 最新要求でない場合は無視する
            guard subscriptionFetchGeneration == fetchGen else { return }
            applySubscriptionState(res.hasPurchased ?? res.isActive)
            tokenBalance = res.totalTokens
            freeRemaining = res.totalTokens
            adFree = res.adFree ?? false
            if let packs = res.packs, !packs.isEmpty {
                self.packs = packs
            }
        } catch {}
    }
    
    /// 購入・復元後にアプリから呼ぶ。StoreKit の検証後に true を送る。
    func setSubscriptionActive(_ active: Bool) async {
        guard let token = appState.authToken else { return }
        guard let url = URL(string: APIClient.baseURL + "/subscription/status") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.allHTTPHeaderFields = APIClient.authHeader(token)
        req.httpBody = try? JSONEncoder().encode(["isActive": active])
        
        _ = try? await URLSession.shared.data(for: req)
        applySubscriptionState(active)
    }
    
    /// サブスク状態を反映し、次回起動用にキャッシュする（一瞬の王冠表示を防ぐ）
    private func applySubscriptionState(_ active: Bool) {
        let resolved = appState.hasDeveloperAccess || active
        appState.isSubscribed = resolved
        isActive = resolved
        let key = "cachedIsSubscribed_\(appState.userId ?? "none")"
        UserDefaults.standard.set(active, forKey: key)
    }
    
    // MARK: - StoreKit 2 購入・復元
    
    /// 商品一覧を読み込む。購入画面表示前に呼ぶ。
    func loadProducts() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            for attempt in 0..<4 {
                let storefront = await Storefront.current
                storefrontCountryCode = storefront?.countryCode
                let loaded = try await Product.products(for: Set(tokenProductIds))
                products = loaded.sorted { $0.price < $1.price }
                if productsMatchStorefront(products, countryCode: storefrontCountryCode) {
                    break
                }
                if attempt < 3 {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                }
            }
            if products.isEmpty {
                errorMessage = String(localized: "error.products_failed")
            }
        } catch {
            errorMessage = String(localized: "error.products_load_failed")
        }
    }

    /// 購入確認と同じ通貨のときだけ StoreKit の表示価格を使う。
    func displayPrice(for product: Product) -> String? {
        guard productsMatchStorefront([product], countryCode: storefrontCountryCode) else { return nil }
        return product.displayPrice
    }

    private func startStorefrontListenerIfNeeded() {
        guard storefrontListenerTask == nil else { return }
        storefrontListenerTask = Task { @MainActor in
            for await storefront in Storefront.updates {
                storefrontCountryCode = storefront.countryCode
                await loadProducts()
            }
        }
    }

    /// 日本ストアでは円以外の商品価格を表示に使わない。請求は購入確認の円になる。
    private func productsMatchStorefront(_ products: [Product], countryCode: String?) -> Bool {
        guard countryCode == "JPN" else { return true }
        return products.allSatisfy { $0.priceFormatStyle.currencyCode == "JPY" }
    }
    
    /// 購入を実行する（最安プランをデフォルトで購入）。
    func purchase() async {
        guard let product = products.first else {
            await loadProducts()
            guard let p = products.first else { return }
            await performPurchase(p)
            return
        }
        await performPurchase(product)
    }

    /// 指定プランを購入する。PaywallView から呼ばれる。
    func purchaseProduct(_ product: Product) async {
        await performPurchase(product)
    }
    
    private func performPurchase(_ product: Product) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                if case .verified(let tx) = verification {
                    await creditPurchase(tx, signedTransaction: verification.jwsRepresentation)
                }
            case .userCancelled:
                break
            case .pending:
                errorMessage = String(localized: "error.purchase_pending")
            @unknown default:
                break
            }
        } catch {
            errorMessage = String(localized: "error.purchase_failed")
        }
    }
    
    // MARK: - 契約状況

    /// 現在有効なサブスクリプションのトランザクション情報を返す
    func currentSubscriptionInfo() async -> (productID: String, expirationDate: Date?, renewalInfo: String?)? {
        return nil
    }

    /// 購入を復元する。
    func restore() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            try await AppStore.sync()
            for await result in Transaction.currentEntitlements {
                if case .verified(let tx) = result, tx.productID == "multiAI.adfree" {
                    await creditPurchase(tx, signedTransaction: result.jwsRepresentation)
                }
            }
            await syncWithBackend()
        } catch {
            errorMessage = String(localized: "error.restore_failed")
        }
    }

    func pack(for productId: String) -> TokenPack? {
        packs.first { $0.productId == productId }
    }

    /// 検証済みの購入をサーバーのアカウント残高へ一度だけ足す。成功してから finish する。
    private func creditPurchase(_ tx: Transaction, signedTransaction: String) async {
        guard let token = appState.authToken else { return }
        guard let url = URL(string: APIClient.baseURL + "/subscription/purchase") else { return }
        struct Body: Encodable {
            let signedTransaction: String
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.allHTTPHeaderFields = APIClient.authHeader(token, deviceId: appState.currentDeviceId())
        req.httpBody = try? JSONEncoder().encode(Body(signedTransaction: signedTransaction))
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
            await tx.finish()
            await syncWithBackend()
        } catch {}
    }
}

struct TokenPack: Codable, Identifiable, Hashable, Sendable {
    let productId: String
    let displayTokens: Int
    let bonusPercent: Int
    let adFree: Bool
    var id: String { productId }

    init(productId: String, displayTokens: Int, bonusPercent: Int, adFree: Bool = false) {
        self.productId = productId
        self.displayTokens = displayTokens
        self.bonusPercent = bonusPercent
        self.adFree = adFree
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        productId = try container.decode(String.self, forKey: .productId)
        displayTokens = try container.decode(Int.self, forKey: .displayTokens)
        bonusPercent = try container.decode(Int.self, forKey: .bonusPercent)
        adFree = try container.decodeIfPresent(Bool.self, forKey: .adFree) ?? false
    }

    static let fallback: [TokenPack] = [
        TokenPack(productId: "multiAI.tokens.500", displayTokens: 5000, bonusPercent: 0),
        TokenPack(productId: "multiAI.tokens.1500", displayTokens: 15750, bonusPercent: 5),
        TokenPack(productId: "multiAI.tokens.3000", displayTokens: 33000, bonusPercent: 10),
        TokenPack(productId: "multiAI.token.5000", displayTokens: 57500, bonusPercent: 15),
        TokenPack(productId: "multiAI.adfree", displayTokens: 5500, bonusPercent: 0, adFree: true),
    ]
}

struct SubscriptionStatusResponse: Codable {
    let isActive: Bool
    let hasPurchased: Bool?
    let freeTokens: Int?
    let purchasedTokens: Int?
    let totalTokens: Int?
    let adFree: Bool?
    let packs: [TokenPack]?
}
