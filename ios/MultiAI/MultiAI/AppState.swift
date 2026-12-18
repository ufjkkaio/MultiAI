import Foundation
import Combine
import Security
import StoreKit

@MainActor
final class AppState: ObservableObject {
    @Published var isAgreed: Bool { didSet { UserDefaults.standard.set(isAgreed, forKey: "isAgreed") } }
    @Published var authToken: String? { didSet { UserDefaults.standard.set(authToken, forKey: "authToken") } }
    @Published var userId: String? { didSet { UserDefaults.standard.set(userId, forKey: "userId") } }
    @Published var isSubscribed: Bool = false

    /// Debug ビルドに開発者キーがある。添付と広告の出し分けに使う。
    var hasDeveloperAccess: Bool {
        let key = Bundle.main.object(forInfoDictionaryKey: "DEVELOPER_ACCESS_KEY") as? String ?? ""
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.hasPrefix("$(")
    }
    @Published var isGuestMode: Bool { didSet { UserDefaults.standard.set(isGuestMode, forKey: "isGuestMode") } }
    @Published var isBootstrappingGuest: Bool = false
    @Published var guestBootstrapError: String? = nil
    /// Apple ログインのセッションが更新できないとき、別のゲストにすり替えずサインインを求める
    @Published var requiresSignIn = false

    // MARK: - レビュー促進
    private static let completedChatsKey = "completedChatsCount"
    private static let firstLaunchDateKey = "firstLaunchDate"

    /// チャット完了時に呼ぶ。条件を満たしたらレビューダイアログを表示する。
    func recordChatCompletionAndRequestReviewIfNeeded() {
        let count = UserDefaults.standard.integer(forKey: Self.completedChatsKey) + 1
        UserDefaults.standard.set(count, forKey: Self.completedChatsKey)

        // 初回起動日を記録（まだなければ）
        if UserDefaults.standard.object(forKey: Self.firstLaunchDateKey) == nil {
            UserDefaults.standard.set(Date(), forKey: Self.firstLaunchDateKey)
        }

        let firstLaunch = UserDefaults.standard.object(forKey: Self.firstLaunchDateKey) as? Date ?? Date()
        let daysSinceLaunch = Calendar.current.dateComponents([.day], from: firstLaunch, to: Date()).day ?? 0

        // 3回以上チャット完了 & 初回起動から2日以上経過
        if count >= 3 && daysSinceLaunch >= 2 {
            // 5回ごとにリクエスト（Apple は年間3回までしか表示しない）
            if count == 3 || count == 8 || count == 20 {
                if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                    SKStoreReviewController.requestReview(in: scene)
                }
            }
        }
    }
    
    /// ログイン/ログアウト等のセッション変更時にインクリメントする更新トリガー
    /// （SwiftUI が authToken の変更だけでは画面更新しきれないケースへの保険）
    @Published var sessionRefreshToken: Int = 0
    
    var isLoggedIn: Bool { authToken != nil }

    private var guestIdService: String {
        // Keychainは同一チーム/バンドルIDで共通になり得るため、バンドル識別子を含めて衝突を避ける
        (Bundle.main.bundleIdentifier ?? "com.multiai.app") + ".guestId"
    }
    
    private let guestIdAccount = "guest_id"
    private let refreshTokenAccount = "refresh_token"
    
    private static func cachedSubscriptionKey(userId: String?) -> String {
        "cachedIsSubscribed_\(userId ?? "none")"
    }
    
    init() {
        self.isAgreed = UserDefaults.standard.bool(forKey: "isAgreed")
        self.authToken = UserDefaults.standard.string(forKey: "authToken")
        self.userId = UserDefaults.standard.string(forKey: "userId")
        self.isGuestMode = UserDefaults.standard.bool(forKey: "isGuestMode")
        let cacheKey = Self.cachedSubscriptionKey(userId: userId)
        self.isSubscribed = hasDeveloperAccess || UserDefaults.standard.bool(forKey: cacheKey)
    }
    
    /// 保存済みトークンが無効・期限切れなら捨て、同じゲストIDでセッションを発行し直します。
    private var sessionRenewTask: Task<Void, Never>?

    func ensureValidSession() async {
        if let existing = sessionRenewTask {
            await existing.value
            return
        }
        let task = Task { @MainActor in
            await self.ensureValidSessionBody()
        }
        sessionRenewTask = task
        await task.value
        sessionRenewTask = nil
    }

    private func ensureValidSessionBody() async {
        guard isAgreed else { return }
        if let token = authToken, await isTokenAccepted(token) { return }
        if await renewSession() { return }
        // ゲストは端末のゲストIDで同じユーザーを発行し直す。Apple ログインは別ユーザーにしない。
        if isGuestMode || userId == nil {
            authToken = nil
            userId = nil
            requiresSignIn = false
            await bootstrapGuestIfNeeded()
            return
        }
        authToken = nil
        userId = nil
        deleteKeychain(account: refreshTokenAccount)
        requiresSignIn = true
    }

    /// 期限切れでも署名が有効なら、同じユーザーの新しいトークンを受け取る。
    private func renewSession() async -> Bool {
        guard let url = URL(string: APIClient.baseURL + "/auth/refresh") else { return false }
        var body: [String: String] = [:]
        if let refresh = loadKeychain(account: refreshTokenAccount) {
            body["refreshToken"] = refresh
        } else if let access = authToken {
            body["accessToken"] = access
        } else {
            return false
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONEncoder().encode(body)
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200 ... 299).contains(status) else { return false }
            let session = try JSONDecoder().decode(AuthResponse.self, from: data)
            applySession(session, isGuest: isGuestMode)
            return true
        } catch {
            return false
        }
    }

    func applySession(_ session: AuthResponse, isGuest: Bool) {
        authToken = session.token
        userId = session.userId
        isGuestMode = isGuest
        requiresSignIn = false
        guestBootstrapError = nil
        if let refresh = session.refreshToken, !refresh.isEmpty {
            saveKeychain(account: refreshTokenAccount, value: refresh)
        }
    }

    /// 401 以外（通信失敗を含む）はトークンを捨てない。
    private func isTokenAccepted(_ token: String) async -> Bool {
        guard let url = URL(string: APIClient.baseURL + "/chat/rooms") else { return true }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        req.allHTTPHeaderFields = APIClient.authHeader(token)
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return status != 401
        } catch {
            return true
        }
    }

    /// 起動時にログイン画面を出さず、ゲストとして利用できるようにトークンを発行します。
    /// 失敗した場合のみ `guestBootstrapError` を設定します。
    func bootstrapGuestIfNeeded() async {
        guard isAgreed else { return }
        guard authToken == nil else { return }
        guard !isBootstrappingGuest else { return }
        
        isBootstrappingGuest = true
        guestBootstrapError = nil
        defer { isBootstrappingGuest = false }
        
        guard let url = URL(string: APIClient.baseURL + "/auth/guest") else {
            guestBootstrapError = String(localized: "error.guest_session")
            return
        }

        guard let guestId = loadOrCreateGuestId() else {
            guestBootstrapError = String(localized: "error.guest_id")
            return
        }
        
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        // guestBootstrap がハングして ProgressView が終わらない事態を避ける
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONEncoder().encode(["guestId": guestId])
        
        do {
            struct GuestBootstrapTimeoutError: Error {}
            let (data, _) = try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
                group.addTask { try await URLSession.shared.data(for: req) }
                group.addTask {
                    try await Task.sleep(nanoseconds: 30 * 1_000_000_000)
                    throw GuestBootstrapTimeoutError()
                }
                let result = try await group.next()!
                group.cancelAll()
                return result
            }
            let res = try JSONDecoder().decode(AuthResponse.self, from: data)
            applySession(res, isGuest: true)
        } catch {
            guestBootstrapError = String(localized: "error.guest_session")
        }
    }
    
    func logout() {
        let refresh = loadKeychain(account: refreshTokenAccount)
        authToken = nil
        userId = nil
        isSubscribed = hasDeveloperAccess
        isGuestMode = false
        requiresSignIn = false
        guestBootstrapError = nil
        deleteKeychain(account: refreshTokenAccount)
        if let refresh, let url = URL(string: APIClient.baseURL + "/auth/logout") {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONEncoder().encode(["refreshToken": refresh])
            Task { _ = try? await URLSession.shared.data(for: req) }
        }
    }

    /// 無料回数を端末に紐づけるID。ログイン後も同じ値を使う。
    func currentDeviceId() -> String? {
        loadOrCreateGuestId()
    }

    private func loadOrCreateGuestId() -> String? {
        if let existing = loadGuestIdFromKeychain() { return existing }
        let newId = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        saveGuestIdToKeychain(newId)
        return newId
    }

    private func loadGuestIdFromKeychain() -> String? {
        loadKeychain(account: guestIdAccount)
    }

    private func saveGuestIdToKeychain(_ id: String) {
        saveKeychain(account: guestIdAccount, value: id)
    }

    private func loadKeychain(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: guestIdService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var data: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &data)
        guard status == errSecSuccess, let d = data as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    private func saveKeychain(account: String, value: String) {
        let idData = value.data(using: .utf8) ?? Data()
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: guestIdService,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [ kSecValueData as String: idData ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        let addQuery = baseQuery.merging(attributes) { _, new in new }
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    private func deleteKeychain(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: guestIdService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
