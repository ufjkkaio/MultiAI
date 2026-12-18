import Foundation

enum APIClient {
    static var baseURL: String {
        ProcessInfo.processInfo.environment["API_BASE_URL"] ?? "https://multiai-production-ac5b.up.railway.app"
    }
    
    static func authHeader(_ token: String, deviceId: String? = nil) -> [String: String] {
        var headers = ["Authorization": "Bearer \(token)"]
        if let deviceId, !deviceId.isEmpty {
            headers["X-Device-Id"] = deviceId
        }
        var developerKey = ProcessInfo.processInfo.environment["DEVELOPER_ACCESS_KEY"] ?? ""
        if developerKey.isEmpty {
            developerKey = Bundle.main.object(forInfoDictionaryKey: "DEVELOPER_ACCESS_KEY") as? String ?? ""
        }
        if !developerKey.isEmpty {
            headers["X-Developer-Key"] = developerKey
        }
        return headers
    }
}

struct Room: Codable, Identifiable, Hashable {
    let id: String
    let name: String?
    let selectedProviders: [String]?
    let selectedModels: [String: String]?
    let createdAt: String?
    enum CodingKeys: String, CodingKey {
        case id, name
        case selectedProviders = "selected_providers"
        case selectedModels = "selected_models"
        case createdAt = "created_at"
    }

    init(id: String, name: String?, selectedProviders: [String]?, selectedModels: [String: String]? = nil, createdAt: String?) {
        self.id = id
        self.name = name
        self.selectedProviders = selectedProviders
        self.selectedModels = selectedModels
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let name = try? container.decodeIfPresent(String.self, forKey: .name)
        let createdAt = (try? container.decodeIfPresent(String.self, forKey: .createdAt)) ?? nil
        let providers: [String]?
        if let list = try? container.decodeIfPresent([String].self, forKey: .selectedProviders) {
            providers = list
        } else if let raw = try? container.decode(String.self, forKey: .selectedProviders),
                  let data = raw.data(using: .utf8),
                  let list = try? JSONDecoder().decode([String].self, from: data) {
            providers = list
        } else {
            providers = nil
        }
        let models = try? container.decodeIfPresent([String: String].self, forKey: .selectedModels)
        self.init(id: id, name: name, selectedProviders: providers, selectedModels: models, createdAt: createdAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(selectedProviders, forKey: .selectedProviders)
        try container.encodeIfPresent(selectedModels, forKey: .selectedModels)
        try container.encodeIfPresent(createdAt, forKey: .createdAt)
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
    static func == (l: Room, r: Room) -> Bool { l.id == r.id }

    /// 返答を求めるAI。未設定なら ChatGPT と Gemini。
    var effectiveProviders: [String] {
        guard let p = selectedProviders, !p.isEmpty else { return ["openai", "gemini"] }
        return p
    }
}

struct ChatModel: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let tier: String
    let tokens: Int
    let paidOnly: Bool
}

struct ChatProvider: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let models: [ChatModel]

    enum CodingKeys: String, CodingKey {
        case id, name, displayName, models
    }

    init(id: String, displayName: String, models: [ChatModel]) {
        self.id = id
        self.displayName = displayName
        self.models = models
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = (try? container.decode(String.self, forKey: .displayName))
            ?? (try? container.decode(String.self, forKey: .name))
            ?? id
        models = (try? container.decode([ChatModel].self, forKey: .models)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(models, forKey: .models)
    }

    var lowerModel: ChatModel? {
        models.filter { !$0.paidOnly }.min { $0.tokens < $1.tokens } ?? models.min { $0.tokens < $1.tokens }
    }

    static let fallback: [ChatProvider] = [
        ChatProvider(id: "openai", displayName: "ChatGPT", models: [
            ChatModel(id: "gpt-4o-mini", name: "GPT-4o mini", tier: "free", tokens: 5, paidOnly: false),
            ChatModel(id: "gpt-5.4-nano", name: "GPT-5.4 nano", tier: "free", tokens: 5, paidOnly: false),
            ChatModel(id: "gpt-5.6-luna", name: "GPT-5.6 Luna", tier: "free", tokens: 5, paidOnly: false),
            ChatModel(id: "gpt-6-luna", name: "GPT-6 Luna", tier: "free", tokens: 5, paidOnly: false),
            ChatModel(id: "gpt-4.1-mini", name: "GPT-4.1 mini", tier: "free", tokens: 10, paidOnly: false),
            ChatModel(id: "gpt-5.4-mini", name: "GPT-5.4 mini", tier: "free", tokens: 15, paidOnly: false),
            ChatModel(id: "gpt-6.1-terra", name: "GPT-6.1 Terra", tier: "free", tokens: 20, paidOnly: false),
            ChatModel(id: "gpt-4.1", name: "GPT-4.1", tier: "free", tokens: 30, paidOnly: false),
            ChatModel(id: "gpt-5.1", name: "GPT-5.1", tier: "free", tokens: 30, paidOnly: false),
            ChatModel(id: "gpt-6-sol", name: "GPT-6 Sol", tier: "free", tokens: 30, paidOnly: false),
            ChatModel(id: "gpt-6.1-sol", name: "GPT-6.1 Sol", tier: "free", tokens: 30, paidOnly: false),
            ChatModel(id: "gpt-6.2-sol", name: "GPT-6.2 Sol", tier: "free", tokens: 30, paidOnly: false),
            ChatModel(id: "gpt-4o", name: "GPT-4o", tier: "free", tokens: 35, paidOnly: false),
            ChatModel(id: "gpt-5.6-terra", name: "GPT-5.6 Terra", tier: "free", tokens: 35, paidOnly: false),
            ChatModel(id: "gpt-5.2", name: "GPT-5.2", tier: "free", tokens: 40, paidOnly: false),
            ChatModel(id: "gpt-5.4", name: "GPT-5.4", tier: "free", tokens: 45, paidOnly: false),
            ChatModel(id: "gpt-5.5", name: "GPT-5.5", tier: "paid", tokens: 85, paidOnly: true),
            ChatModel(id: "gpt-5.6-sol", name: "GPT-5.6 Sol", tier: "paid", tokens: 85, paidOnly: true),
            ChatModel(id: "gpt-6.2-astra", name: "GPT-6.2 Astra", tier: "paid", tokens: 120, paidOnly: true),
            ChatModel(id: "gpt-6.3-astra", name: "GPT-6.3 Astra", tier: "paid", tokens: 120, paidOnly: true),
            ChatModel(id: "gpt-6-astra", name: "GPT-6 Astra", tier: "paid", tokens: 145, paidOnly: true),
        ]),
        ChatProvider(id: "gemini", displayName: "Gemini", models: [
            ChatModel(id: "gemini-3-flash-preview", name: "Gemini 3 Flash", tier: "free", tokens: 10, paidOnly: false),
            ChatModel(id: "gemini-3.1-flash-lite", name: "Gemini 3.1 Flash-Lite", tier: "free", tokens: 10, paidOnly: false),
            ChatModel(id: "gemini-3.6-flash", name: "Gemini 3.6 Flash", tier: "free", tokens: 15, paidOnly: false),
            ChatModel(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash", tier: "free", tokens: 15, paidOnly: false),
            ChatModel(id: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen", tier: "free", tokens: 25, paidOnly: false),
            ChatModel(id: "gemini-helium", name: "Gemini Helium", tier: "free", tokens: 25, paidOnly: false),
            ChatModel(id: "gemini-4-neon", name: "Gemini 4 Neon", tier: "free", tokens: 45, paidOnly: false),
            ChatModel(id: "gemini-4-carbon", name: "Gemini 4 Carbon", tier: "paid", tokens: 60, paidOnly: true),
        ]),
        ChatProvider(id: "claude", displayName: "Claude", models: [
            ChatModel(id: "claude-haiku-5-5", name: "Haiku 5.5", tier: "free", tokens: 5, paidOnly: false),
            ChatModel(id: "claude-sonnet-5", name: "Sonnet 5", tier: "free", tokens: 30, paidOnly: false),
            ChatModel(id: "claude-sonnet-5-5", name: "Sonnet 5.5", tier: "free", tokens: 30, paidOnly: false),
            ChatModel(id: "claude-sonnet-4-6", name: "Sonnet 4.6", tier: "free", tokens: 45, paidOnly: false),
            ChatModel(id: "claude-opus-5-5", name: "Opus 5.5", tier: "paid", tokens: 60, paidOnly: true),
            ChatModel(id: "claude-opus-4-6", name: "Opus 4.6", tier: "paid", tokens: 75, paidOnly: true),
            ChatModel(id: "claude-opus-4-7", name: "Opus 4.7", tier: "paid", tokens: 75, paidOnly: true),
            ChatModel(id: "claude-opus-4-8", name: "Opus 4.8", tier: "paid", tokens: 75, paidOnly: true),
            ChatModel(id: "claude-opus-5", name: "Opus 5", tier: "paid", tokens: 75, paidOnly: true),
            ChatModel(id: "claude-fable-5-2", name: "Fable 5.2", tier: "paid", tokens: 120, paidOnly: true),
            ChatModel(id: "claude-fable-5", name: "Fable 5", tier: "paid", tokens: 145, paidOnly: true),
            ChatModel(id: "claude-fable-5-1", name: "Fable 5.1", tier: "paid", tokens: 145, paidOnly: true),
        ]),
        ChatProvider(id: "grok", displayName: "Grok", models: [
            ChatModel(id: "grok-4.20-0309-non-reasoning", name: "Grok 4.20", tier: "free", tokens: 15, paidOnly: false),
            ChatModel(id: "grok-4.20-0309-reasoning", name: "Grok 4.20 Reasoning", tier: "free", tokens: 15, paidOnly: false),
            ChatModel(id: "grok-4.3", name: "Grok 4.3", tier: "free", tokens: 15, paidOnly: false),
            ChatModel(id: "grok-4.5", name: "Grok 4.5", tier: "free", tokens: 25, paidOnly: false),
            ChatModel(id: "grok-4.6", name: "Grok 4.6", tier: "free", tokens: 25, paidOnly: false),
            ChatModel(id: "grok-4.7", name: "Grok 4.7", tier: "free", tokens: 25, paidOnly: false),
        ]),
    ]
}

struct ImageAttachment: Codable, Sendable {
    let base64: String
    let mediaType: String
    let filename: String?
    enum CodingKeys: String, CodingKey {
        case base64
        case mediaType
        case filename
    }
    init(base64: String, mediaType: String, filename: String? = nil) {
        self.base64 = base64
        self.mediaType = mediaType
        self.filename = filename
    }
    /// 画像として表示するか（ファイルは filename があり mediaType が image でない）
    var isImage: Bool {
        mediaType.lowercased().hasPrefix("image/") && (filename == nil || filename?.isEmpty == true)
    }
}

struct Message: Codable, Identifiable, Sendable {
    let id: String
    let role: String
    let provider: String?
    let content: String
    let expandedFromId: String?
    let attachmentBase64: String?
    let attachmentMediaType: String?
    let attachments: [ImageAttachment]?
    let createdAt: String?
    enum CodingKeys: String, CodingKey {
        case id, role, provider, content, createdAt
        case expandedFromId = "expanded_from_id"
        case attachmentBase64 = "attachment_base64"
        case attachmentMediaType = "attachment_media_type"
        case attachments
    }
    /// 1枚用レガシーと複数枚用 attachments のどちらでも使える
    var effectiveAttachments: [ImageAttachment] {
        if let a = attachments, !a.isEmpty { return a }
        if let b = attachmentBase64, let m = attachmentMediaType {
            return [ImageAttachment(base64: b, mediaType: m)]
        }
        return []
    }
}

struct SendMessageResponse: Codable, Sendable {
    let userMessage: UserMessagePart
    let assistantMessages: [Message]
    let errors: [ProviderError]?
}

struct UserMessagePart: Codable, Sendable {
    let content: String
}

/// エラー応答 body（バックグラウンドでデコードするため APIClient に配置）
struct ErrorBody: Codable, Sendable {
    let error: String?
    let code: String?
    let errorCode: String?
}

/// prepare_only 用レスポンス（2体時は別接続ストリームで完了順に届ける）
struct PrepareResponse: Codable, Sendable {
    let userMessage: UserMessageSSE
    enum CodingKeys: String, CodingKey {
        case userMessage = "user_message"
    }
}

/// SSE "user" イベント用（id, attachments 配列）
struct UserMessageSSE: Codable, Sendable {
    let id: String?
    let content: String
    let attachmentBase64: String?
    let attachmentMediaType: String?
    let attachments: [ImageAttachment]?
    let createdAt: String?
    enum CodingKeys: String, CodingKey {
        case id, content, createdAt
        case attachmentBase64 = "attachment_base64"
        case attachmentMediaType = "attachment_media_type"
        case attachments
    }
    var effectiveAttachments: [ImageAttachment] {
        if let a = attachments, !a.isEmpty { return a }
        if let b = attachmentBase64, let m = attachmentMediaType {
            return [ImageAttachment(base64: b, mediaType: m)]
        }
        return []
    }
}

struct ProviderError: Codable, Sendable {
    let provider: String?
    let error: String?
    let errorCode: String?
}

struct ChunkEvent: Codable, Sendable {
    let provider: String
    let delta: String
}

/// メッセージ検索APIの1件
struct MessageSearchResult: Codable, Identifiable {
    let messageId: String
    let roomId: String
    let roomName: String
    let role: String
    let provider: String?
    let content: String
    let createdAt: String?
    var id: String { messageId }
    enum CodingKeys: String, CodingKey {
        case messageId = "message_id"
        case roomId = "room_id"
        case roomName = "room_name"
        case role, provider, content
        case createdAt = "created_at"
    }
}

struct MessageSearchResponse: Codable {
    let results: [MessageSearchResult]
}
