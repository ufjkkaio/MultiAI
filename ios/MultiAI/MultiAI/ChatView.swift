import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

private struct PickableImage: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { data in
            PickableImage(data: data)
        }
    }
}

struct ChatView: View {
    let roomId: String
    var roomName: String?
    /// 画面表示時のAI選択（ルームのAPI値）。切り替えはこの画面内の @State だけで行う
    let initialProviders: [String]
    let initialModels: [String: String]
    var onRoomUpdated: (() -> Void)?

    @EnvironmentObject var appState: AppState
    @EnvironmentObject var subscriptionManager: SubscriptionManager
    @EnvironmentObject var themeManager: ThemeManager
    @State private var displayName: String
    @State private var activeProviders: [String]
    @State private var selectedModels: [String: String]
    @State private var providerCatalog: [ChatProvider] = ChatProvider.fallback
    @State private var messages: [Message] = []
    @State private var inputText = ""
    @State private var isSending = false
    /// 今回の送信で完了したAIの数（進捗表示用）。送信開始で0に、各 message イベントで+1
    @State private var completedResponseCount = 0
    /// 今回の送信に写真・ファイルが含まれているか（ストリーミング表示の差別化用）
    @State private var sendingWithAttachments = false
    /// 今回の送信でサーバーから「user」イベントを受信したか（接続切断時のメッセージ分岐用）
    @State private var didReceiveUserEventThisSend = false
    @State private var errorMessage: String?
    @FocusState private var isInputFocused: Bool
    @State private var showEditNameSheet = false
    @State private var showCopiedFeedback = false
    @State private var scrollTrigger = UUID()
    @State private var contentWidth: CGFloat = 400
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var selectedImageDatas: [Data] = []
    @State private var showFileImporter = false
    /// 選択時に読み込んだファイル（送信時にURLアクセス不要）
    @State private var selectedFileData: [(filename: String, mediaType: String, data: Data)] = []
    @State private var didRefreshFreeRemainingForThisSend = false

    init(roomId: String, roomName: String? = nil, initialProviders: [String], initialModels: [String: String] = [:], onRoomUpdated: (() -> Void)? = nil) {
        self.roomId = roomId
        self.roomName = roomName
        self.initialProviders = initialProviders
        self.initialModels = initialModels
        self.onRoomUpdated = onRoomUpdated
        _displayName = State(initialValue: Self.displayName(from: roomName, roomId: roomId))
        _activeProviders = State(initialValue: initialProviders)
        _selectedModels = State(initialValue: initialModels)
    }

    private static func displayName(from name: String?, roomId: String) -> String {
        if let n = name, !n.isEmpty { return n }
        return String(roomId.prefix(8)) + "..."
    }

    private var palette: AppTheme.Palette { themeManager.palette }

    private var canUsePaidModels: Bool {
        appState.isSubscribed || appState.hasDeveloperAccess
    }

    private var visibleProviders: [ChatProvider] {
        providerCatalog
    }

    private var hasPendingAttachment: Bool {
        !selectedImageDatas.isEmpty || !selectedFileData.isEmpty
    }

    private var sendTokenCost: Int {
        let modelTokens = selectedModels.reduce(0) { sum, pair in
            let tokens = providerCatalog.first { $0.id == pair.key }?.models.first { $0.id == pair.value }?.tokens ?? 0
            return sum + tokens
        }
        return modelTokens + (hasPendingAttachment ? 5 : 0)
    }

    private var aiMenuIcon: String {
        if activeProviders.count > 2 { return "person.3.fill" }
        if activeProviders.count == 2 { return "person.2.fill" }
        return "sparkles"
    }

    /// 吹き出しの最大幅比率。幅が広い端末（iPad等）では余白を減らすため大きくする
    private var bubbleWidthRatio: CGFloat { contentWidth > 500 ? 0.88 : 0.7 }

    private func chooseModel(providerId: String, model: ChatModel?) {
        if let model, model.paidOnly, !canUsePaidModels {
            errorMessage = String(localized: "error.model_requires_purchase")
            return
        }
        if let model {
            selectedModels[providerId] = model.id
        } else {
            guard selectedModels.count > 1 else { return }
            selectedModels.removeValue(forKey: providerId)
        }
        activeProviders = Array(selectedModels.keys)
        Task { await updateRoomProviders(selectedModels) }
    }

    private func seedModelsIfNeeded(from list: [ChatProvider]) {
        guard selectedModels.isEmpty else { return }
        let seeds = activeProviders.isEmpty ? ["openai", "gemini"] : activeProviders
        for id in seeds {
            if let model = list.first(where: { $0.id == id })?.lowerModel {
                selectedModels[id] = model.id
            }
        }
        activeProviders = Array(selectedModels.keys)
    }

    private func loadProviders() async {
        seedModelsIfNeeded(from: providerCatalog)
        guard let token = appState.authToken,
              let url = URL(string: APIClient.baseURL + "/chat/providers") else { return }
        var req = URLRequest(url: url)
        req.allHTTPHeaderFields = APIClient.authHeader(token)
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            let list = try JSONDecoder().decode([ChatProvider].self, from: data)
            guard !list.isEmpty else { return }
            providerCatalog = list
            var next = selectedModels
            for (providerId, modelId) in selectedModels {
                guard let provider = list.first(where: { $0.id == providerId }) else {
                    next.removeValue(forKey: providerId)
                    continue
                }
                if !provider.models.contains(where: { $0.id == modelId }) {
                    let aliases = [
                        "gemini-2.5-pro": "gemini-3.8-flash",
                        "gemini-2.5-flash": "gemini-3.1-flash-lite",
                        "gemini-3.5-flash": "gemini-3.8-flash",
                        "gemini-3.7-flash": "gemini-3.8-flash",
                        "gemini-4-argon": "gemini-4-carbon",
                        "gpt-5": "gpt-5.1",
                        "gpt-5-mini": "gpt-5.4-mini",
                        "gpt-5-nano": "gpt-5.4-nano",
                        "o3": "gpt-4.1",
                    ]
                    let replacement = aliases[modelId].flatMap { id in
                        provider.models.first(where: { $0.id == id })
                    }
                    if let fallback = replacement ?? provider.lowerModel {
                        next[providerId] = fallback.id
                    }
                }
            }
            if next.isEmpty {
                let seeds = activeProviders.isEmpty ? ["openai", "gemini"] : activeProviders
                for id in seeds {
                    if let model = list.first(where: { $0.id == id })?.lowerModel {
                        next[id] = model.id
                    }
                }
            }
            let changed = next != selectedModels
            selectedModels = next
            activeProviders = Array(selectedModels.keys)
            if changed, !selectedModels.isEmpty {
                Task { await updateRoomProviders(selectedModels) }
            }
        } catch {}
    }

    private func updateRoomProviders(_ models: [String: String]) async {
        struct PatchBody: Encodable {
            let selected_models: [String: String]
        }
        guard let token = appState.authToken else { return }
        guard let url = URL(string: APIClient.baseURL + "/chat/rooms/\(roomId)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.allHTTPHeaderFields = APIClient.authHeader(token)
        req.httpBody = try? JSONEncoder().encode(PatchBody(selected_models: models))
        _ = try? await URLSession.shared.data(for: req)
        // ここで onRoomUpdated を呼ぶと親が再描画して ChatView が再生成されるため呼ばない
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                messagesArea
                if let err = errorMessage {
                    errorBanner(err)
                }
                aiDisclaimer
                inputArea
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: geo.size.width) { _, w in contentWidth = max(200, w) }
            .onAppear { contentWidth = max(200, geo.size.width) }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .background(palette.background)
        .task { await loadProviders() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button {
                    showEditNameSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Text(displayName)
                            .font(AppTheme.headlineFont)
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                        Image(systemName: "pencil")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                .buttonStyle(.plain)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach(visibleProviders) { provider in
                        Menu(provider.displayName) {
                            Button {
                                chooseModel(providerId: provider.id, model: nil)
                            } label: {
                                Label(String(localized: "chat.model_none"), systemImage: selectedModels[provider.id] == nil ? "checkmark" : "")
                            }
                            ForEach(provider.models) { model in
                                Button {
                                    chooseModel(providerId: provider.id, model: model)
                                } label: {
                                    let mark = selectedModels[provider.id] == model.id ? "checkmark" : ""
                                    Label("\(model.name)  \(model.tokens)", systemImage: mark)
                                }
                            }
                        }
                    }
                } label: {
                    ToolbarIconLabel(systemName: aiMenuIcon, palette: palette, tint: palette.accent)
                }
            }
        }
        .toolbarBackground(palette.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .overlay {
            if showCopiedFeedback {
                VStack {
                    Text(String(localized: "chat.copied"))
                        .font(AppTheme.captionFont.weight(.semibold))
                        .foregroundStyle(palette.background)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(palette.textPrimary.opacity(0.92))
                        .clipShape(Capsule())
                        .padding(.top, 12)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
                .animation(.easeInOut(duration: 0.2), value: showCopiedFeedback)
            }
        }
        .onAppear {
            loadMessages()
        }
        .sheet(isPresented: $showEditNameSheet) {
            EditRoomNameSheet(
                currentName: displayName,
                onSave: { newName in
                    displayName = newName.isEmpty ? String(roomId.prefix(8)) + "..." : newName
                    showEditNameSheet = false
                    Task {
                        await updateRoomName(newName)
                        onRoomUpdated?()
                    }
                },
                onCancel: { showEditNameSheet = false }
            )
        }
    }

    private var messagesArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(orderedMessages) { msg in
                        MessageRow(
                            message: msg,
                            palette: palette,
                            maxBubbleWidth: contentWidth * bubbleWidthRatio,
                            onCopy: {
                                showCopiedFeedback = true
                                Task { @MainActor in
                                    try? await Task.sleep(for: .seconds(1.5))
                                    showCopiedFeedback = false
                                }
                            }
                        )
                        .id(msg.id)
                    }
                    if isSending {
                        typingIndicator
                            .id("typing")
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    isInputFocused = false
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .onChange(of: messages.count) { _, _ in
                scrollToLast(proxy: proxy)
            }
            .onChange(of: scrollTrigger) { _, _ in
                scrollToLast(proxy: proxy)
            }
            .onChange(of: isSending) { _, sending in
                if sending { scrollToTyping(proxy: proxy) }
            }
        }
    }

    /// 同じ質問への返答は OpenAI、Gemini、Claude、Grok の順。選んでいない相手は飛ばす。
    private var orderedMessages: [Message] {
        let ranks = Dictionary(uniqueKeysWithValues: messages.enumerated().map { ($0.element.id, $0.offset) })
        var result: [Message] = []
        var replies: [Message] = []
        func flush() {
            replies.sort { lhs, rhs in
                let left = providerRank(lhs.provider)
                let right = providerRank(rhs.provider)
                if left != right { return left < right }
                return (ranks[lhs.id] ?? 0) < (ranks[rhs.id] ?? 0)
            }
            result.append(contentsOf: replies)
            replies.removeAll()
        }
        for message in messages {
            if message.role == "user" {
                flush()
                result.append(message)
            } else {
                replies.append(message)
            }
        }
        flush()
        return result
    }

    private func providerRank(_ provider: String?) -> Int {
        switch provider {
        case "openai": return 0
        case "gemini": return 1
        case "claude", "anthropic": return 2
        case "grok", "xai": return 3
        default: return 9
        }
    }

    /// ストリーミング中のメッセージの合計文字数（進捗の増分に利用）
    private var streamingCharacterCount: Int {
        messages
            .filter { $0.id.hasPrefix("streaming-") }
            .reduce(0) { $0 + $1.content.count }
    }

    /// 0〜100 の進捗。完了数 + ストリーミングで受け取った文字数で増加
    private var sendingProgressValue: Double {
        let total = Double(max(1, activeProviders.count))
        let completed = Double(completedResponseCount)
        let remaining = total - completed
        guard remaining > 0 else { return 100 }
        let completedPart = (completed / total) * 100
        let estimatedCharsPerResponse = 500.0
        let streamingChars = Double(streamingCharacterCount)
        let streamingRatio = min(1.0, streamingChars / (remaining * estimatedCharsPerResponse))
        let streamingPart = (remaining / total) * 100 * streamingRatio
        return min(100, completedPart + streamingPart)
    }

    private var typingIndicator: some View {
        let total = max(1, activeProviders.count)
        let statusText = sendingWithAttachments
            ? String(format: String(localized: "chat.processing_format"), completedResponseCount, total)
            : String(localized: "chat.typing")
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView()
                    .scaleEffect(0.85)
                    .tint(palette.accent)
                Text(statusText)
                    .font(AppTheme.captionFont)
                    .foregroundStyle(palette.textSecondary)
            }
            if sendingWithAttachments {
                ProgressView(value: sendingProgressValue, total: 100)
                    .tint(palette.accent)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(palette.hairline, lineWidth: 1)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scrollToTyping(proxy: ScrollViewProxy) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo("typing", anchor: .bottom)
            }
        }
    }

    private func scrollToLast(proxy: ScrollViewProxy) {
        if isSending {
            scrollToTyping(proxy: proxy)
            return
        }
        guard let last = orderedMessages.last else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            withAnimation(.easeOut(duration: 0.15)) {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }

    private func errorBanner(_ text: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.errorRed)
            Text(text)
                .font(AppTheme.captionFont)
                .foregroundStyle(palette.errorRed)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(palette.errorRed.opacity(0.12))
    }

    private var inputArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            if sendTokenCost > 0 {
                Text(String(format: String(localized: "chat.token_cost"), sendTokenCost))
                    .font(AppTheme.captionFont)
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, 16)
            }
            if !selectedImageDatas.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(selectedImageDatas.enumerated()), id: \.offset) { index, data in
                            if let uiImage = UIImage(data: data) {
                                ZStack(alignment: .topTrailing) {
                                    Image(uiImage: uiImage)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 72, height: 72)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                    Button {
                                        removeSelectedImage(at: index)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.body)
                                            .foregroundStyle(.white)
                                            .shadow(radius: 1)
                                    }
                                    .padding(4)
                                }
                            }
                        }
                    }
                    .padding(.horizontal)
                }
                .frame(height: 80)
            }
            if !selectedFileData.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(selectedFileData.enumerated()), id: \.offset) { index, item in
                        HStack(spacing: 4) {
                            Image(systemName: "doc.fill")
                                .font(.caption)
                                .foregroundStyle(palette.textSecondary)
                            Text(item.filename)
                                .font(.caption)
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                            Button {
                                selectedFileData.remove(at: index)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.surfaceElevated)
                        .clipShape(Capsule())
                    }
                }
                .padding(.horizontal)
            }
            HStack(alignment: .bottom, spacing: 6) {
                HStack(spacing: 4) {
                        PhotosPicker(
                            selection: $selectedPhotoItems,
                            maxSelectionCount: 5,
                            matching: .images
                        ) {
                            Image(systemName: "photo")
                                .font(.title3)
                                .foregroundStyle(palette.textPrimary)
                                .frame(width: 32, height: 32)
                        }
                        .onChange(of: selectedPhotoItems) { _, newItems in
                            Task {
                                var datas: [Data] = []
                                for item in newItems {
                                    if let d = try? await item.loadTransferable(type: PickableImage.self)?.data {
                                        datas.append(d)
                                    }
                                }
                                await MainActor.run { selectedImageDatas = datas }
                            }
                        }
                        Button {
                            showFileImporter = true
                        } label: {
                            Image(systemName: "doc.badge.plus")
                                .font(.title3)
                                .foregroundStyle(palette.textPrimary)
                                .frame(width: 32, height: 32)
                        }
                        .fileImporter(
                            isPresented: $showFileImporter,
                            allowedContentTypes: [.pdf, .plainText, .image],
                            allowsMultipleSelection: true
                        ) { result in
                            switch result {
                            case .success(let urls):
                                var list: [(filename: String, mediaType: String, data: Data)] = []
                                var imageDatas: [Data] = []
                                var skipped = false
                                for url in urls {
                                    guard url.startAccessingSecurityScopedResource() else { continue }
                                    defer { url.stopAccessingSecurityScopedResource() }
                                    guard let data = try? Data(contentsOf: url) else { continue }
                                    let name = url.lastPathComponent
                                    switch url.pathExtension.lowercased() {
                                    case "pdf":
                                        list.append((filename: name, mediaType: "application/pdf", data: data))
                                    case "txt", "text":
                                        list.append((filename: name, mediaType: "text/plain", data: data))
                                    case "jpg", "jpeg", "png", "heic", "webp":
                                        imageDatas.append(data)
                                    default:
                                        skipped = true
                                    }
                                }
                                selectedFileData = list
                                if !imageDatas.isEmpty {
                                    selectedImageDatas.append(contentsOf: imageDatas)
                                }
                                if skipped && list.isEmpty && imageDatas.isEmpty {
                                    errorMessage = String(localized: "error.file_type_unsupported")
                                }
                            case .failure:
                                break
                            }
                        }
                }
                TextField(String(localized: "chat.input_placeholder"), text: $inputText, axis: .vertical)
                    .layoutPriority(1)
                .focused($isInputFocused)
                .textFieldStyle(.plain)
                .padding(.horizontal, 4)
                .padding(.vertical, 8)
                .lineLimit(1...5)
                .foregroundStyle(palette.textPrimary)

                Button {
                    isInputFocused = false
                    sendMessage()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(canSend ? palette.background : palette.textSecondary)
                        .frame(width: 34, height: 34)
                        .background(canSend ? palette.accent : palette.surfaceElevated)
                        .clipShape(Circle())
                }
                .disabled(!canSend)
            }
            .padding(.leading, 8)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .stroke(palette.hairline, lineWidth: 1)
            )
            .padding(.horizontal, 12)
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(palette.background)
    }

    private var aiDisclaimer: some View {
        Text(String(localized: "chat.ai_disclaimer"))
            .font(.system(size: 11, design: .rounded))
            .foregroundStyle(palette.textSecondary.opacity(0.85))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    /// 文章か添付があり、かつ（送信中でない または 1件以上AIが完了済みで次の送信可）
    private var canSend: Bool {
        let hasText = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return (hasText || hasPendingAttachment) && (!isSending || completedResponseCount >= 1)
    }

    private func removeSelectedImage(at index: Int) {
        guard index < selectedImageDatas.count else { return }
        selectedImageDatas.remove(at: index)
        if index < selectedPhotoItems.count {
            selectedPhotoItems.remove(at: index)
        }
    }

    private func loadMessages() {
        guard let token = appState.authToken else { return }
        guard let url = URL(string: APIClient.baseURL + "/chat/rooms/\(roomId)/messages") else { return }
        var req = URLRequest(url: url)
        req.allHTTPHeaderFields = APIClient.authHeader(token)

        Task {
            do {
                let (data, _) = try await URLSession.shared.data(for: req)
                let dec = JSONDecoder()
                dec.keyDecodingStrategy = .convertFromSnakeCase
                let res = try dec.decode(MessagesResponse.self, from: data)
                await MainActor.run {
                    messages = res.messages
                }
            } catch {
                await MainActor.run { errorMessage = String(localized: "error.history_load_failed") }
            }
        }
    }

    private func updateRoomName(_ name: String) async {
        guard let token = appState.authToken else { return }
        guard let url = URL(string: APIClient.baseURL + "/chat/rooms/\(roomId)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.allHTTPHeaderFields = APIClient.authHeader(token)
        req.httpBody = try? JSONEncoder().encode(["name": name])
        _ = try? await URLSession.shared.data(for: req)
    }

    private func sendMessage() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let token = appState.authToken else { return }

        struct AttachmentPayload: Encodable {
            let image_base64: String
            let image_media_type: String
        }
        var attachmentsPayload: [AttachmentPayload] = []
        for data in selectedImageDatas {
            guard let uiImage = UIImage(data: data) else { continue }
            let maxSide: CGFloat = 384
            let scale = min(maxSide / max(uiImage.size.width, uiImage.size.height), 1)
            let size = CGSize(width: uiImage.size.width * scale, height: uiImage.size.height * scale)
            UIGraphicsBeginImageContextWithOptions(size, true, 1)
            uiImage.draw(in: CGRect(origin: .zero, size: size))
            let resized = UIGraphicsGetImageFromCurrentImageContext()
            UIGraphicsEndImageContext()
            if let jpeg = (resized ?? uiImage).jpegData(compressionQuality: 0.4) {
                attachmentsPayload.append(AttachmentPayload(image_base64: jpeg.base64EncodedString(), image_media_type: "image/jpeg"))
            }
        }

        struct FilePayload: Encodable {
            let content_base64: String
            let media_type: String
            let filename: String
        }
        var filesPayload: [FilePayload] = []
        for item in selectedFileData {
            filesPayload.append(FilePayload(content_base64: item.data.base64EncodedString(), media_type: item.mediaType, filename: item.filename))
        }
        guard !text.isEmpty || !attachmentsPayload.isEmpty || !filesPayload.isEmpty else { return }

        guard let requestURL = URL(string: APIClient.baseURL + "/chat/rooms/\(roomId)/messages") else { return }
        struct ModelChoice: Encodable {
            let providerId: String
            let modelId: String
        }
        struct SendBody: Encodable {
            let content: String
            let models: [ModelChoice]
            let attachments: [AttachmentPayload]?
            let files: [FilePayload]?
        }
        let body: Data
        do {
            body = try JSONEncoder().encode(SendBody(
                content: text,
                models: selectedModels.map { ModelChoice(providerId: $0.key, modelId: $0.value) },
                attachments: attachmentsPayload.isEmpty ? nil : attachmentsPayload,
                files: filesPayload.isEmpty ? nil : filesPayload
            ))
        } catch {
            errorMessage = String(localized: "error.send_prepare_failed")
            return
        }

        var req = URLRequest(url: requestURL)
        req.httpMethod = "POST"
        var headers = APIClient.authHeader(token, deviceId: appState.currentDeviceId())
        headers["Content-Type"] = "application/json"
        req.allHTTPHeaderFields = headers
        req.httpBody = body

        let optimisticAttachments: [ImageAttachment] = attachmentsPayload.map {
            ImageAttachment(base64: $0.image_base64, mediaType: $0.image_media_type, filename: nil)
        } + selectedFileData.map {
            ImageAttachment(base64: $0.data.base64EncodedString(), mediaType: $0.mediaType, filename: $0.filename)
        }
        let optimisticMessage = Message(
            id: "optimistic-\(UUID().uuidString)",
            role: "user",
            provider: nil,
            content: text,
            expandedFromId: nil,
            attachmentBase64: nil,
            attachmentMediaType: nil,
            attachments: optimisticAttachments.isEmpty ? nil : optimisticAttachments,
            createdAt: nil
        )
        messages.append(optimisticMessage)

        isSending = true
        completedResponseCount = 0
        didReceiveUserEventThisSend = false
        sendingWithAttachments = !attachmentsPayload.isEmpty || !filesPayload.isEmpty
        didRefreshFreeRemainingForThisSend = false
        inputText = ""
        selectedPhotoItems = []
        selectedImageDatas = []
        selectedFileData = []
        errorMessage = nil

        // 送信はバックグラウンドで実行（即表示の描画でメインが重くならないようにする）
        Task.detached(priority: .userInitiated) {
            do {
                let (bytes, urlResponse) = try await URLSession.shared.bytes(for: req)
                let http = urlResponse as? HTTPURLResponse

                if http?.statusCode == 403 {
                    var data = Data()
                    for try await byte in bytes { data.append(byte) }
                    let dataCopy = data
                    await MainActor.run {
                        let err = try? JSONDecoder().decode(ErrorBody.self, from: dataCopy)
                        messages = messages.filter { !$0.id.hasPrefix("optimistic-") }
                        if err?.code == "INSUFFICIENT_TOKENS" || err?.errorCode == "E04" {
                            errorMessage = String(localized: "error.e04")
                        } else if err?.code == "MODEL_REQUIRES_PURCHASE" {
                            errorMessage = String(localized: "error.model_requires_purchase")
                        } else {
                            errorMessage = codedErrorMessage(err?.errorCode)
                        }
                        completedResponseCount = 0
                        isSending = false
                    }
                    return
                }
                if http?.statusCode == 429 {
                    var data = Data()
                    for try await byte in bytes { data.append(byte) }
                    let dataCopy = data
                    await MainActor.run {
                        let err = try? JSONDecoder().decode(ErrorBody.self, from: dataCopy)
                        messages = messages.filter { !$0.id.hasPrefix("optimistic-") }
                        errorMessage = codedErrorMessage("E02")
                        completedResponseCount = 0
                        isSending = false
                    }
                    return
                }

                guard http?.value(forHTTPHeaderField: "Content-Type")?.contains("text/event-stream") == true else {
                    var data = Data()
                    for try await byte in bytes { data.append(byte) }
                    let dataCopy = data
                    await MainActor.run {
                        if let res = try? JSONDecoder().decode(SendMessageResponse.self, from: dataCopy) {
                            messages = messages.filter { !$0.id.hasPrefix("optimistic-") }
                            messages.append(Message(id: UUID().uuidString, role: "user", provider: nil, content: res.userMessage.content, expandedFromId: nil, attachmentBase64: nil, attachmentMediaType: nil, attachments: nil, createdAt: nil))
                            messages.append(contentsOf: res.assistantMessages)
                        } else {
                            messages = messages.filter { !$0.id.hasPrefix("optimistic-") }
                            errorMessage = String(localized: "error.send_failed")
                        }
                        completedResponseCount = 0
                        isSending = false
                        if !didRefreshFreeRemainingForThisSend {
                            didRefreshFreeRemainingForThisSend = true
                            Task { await subscriptionManager.refreshSubscriptionStatus() }
                        }
                    }
                    return
                }

                var buffer = Data()
                for try await byte in bytes {
                    buffer.append(byte)
                    while let str = String(data: buffer, encoding: .utf8),
                          let range = str.range(of: "\n\n") {
                        let event = String(str[..<range.lowerBound])
                        let rest = String(str[range.upperBound...])
                        buffer = Data(rest.utf8)
                        await processSSEEvent(event)
                    }
                }
            } catch {
                print("[MultiAI] 送信エラー: \(error)")
                await MainActor.run {
                    messages = messages.filter { !$0.id.hasPrefix("optimistic-") }
                    if didReceiveUserEventThisSend {
                        errorMessage = String(localized: "error.send_partial")
                        loadMessages()
                    } else {
                        errorMessage = String(localized: "error.send_failed")
                    }
                    completedResponseCount = 0
                    isSending = false
                }
            }
        }
    }

    /// 受信済み Data を SSE として解析し、各イベントを processSSEEvent に渡す（prepare_only 未対応サーバー用フォールバック）
    private func processSSEData(_ data: Data) async {
        guard let str = String(data: data, encoding: .utf8) else { return }
        let events = str.components(separatedBy: "\n\n")
        for event in events {
            let trimmed = event.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                await processSSEEvent(trimmed)
            }
        }
    }

    private func processSSEEvent(_ raw: String) async {
        var eventType = ""
        var dataStr = ""
        for line in raw.components(separatedBy: "\n") {
            if line.hasPrefix("event: ") {
                eventType = String(line.dropFirst(7))
            } else if line.hasPrefix("data: ") {
                dataStr = String(line.dropFirst(6))
            }
        }
        guard let data = dataStr.data(using: .utf8) else { return }
        await MainActor.run {
            switch eventType {
            case "user":
                didReceiveUserEventThisSend = true
                let dec = JSONDecoder()
                dec.keyDecodingStrategy = .convertFromSnakeCase
                if let u = try? dec.decode(UserMessageSSE.self, from: data) {
                    let newMsg = Message(
                        id: u.id ?? UUID().uuidString,
                        role: "user",
                        provider: nil,
                        content: u.content,
                        expandedFromId: nil,
                        attachmentBase64: u.attachmentBase64,
                        attachmentMediaType: u.attachmentMediaType,
                        attachments: u.effectiveAttachments.isEmpty ? nil : u.effectiveAttachments,
                        createdAt: u.createdAt
                    )
                    messages = messages.filter { !$0.id.hasPrefix("optimistic-") } + [newMsg]
                }
            case "chunk":
                if let c = try? JSONDecoder().decode(ChunkEvent.self, from: data), !c.delta.isEmpty {
                    let streamId = "streaming-\(c.provider)"
                    if let idx = messages.firstIndex(where: { $0.id == streamId }) {
                        let cur = messages[idx]
                        let updated = Message(id: streamId, role: "assistant", provider: c.provider, content: cur.content + c.delta, expandedFromId: nil, attachmentBase64: nil, attachmentMediaType: nil, attachments: nil, createdAt: nil)
                        messages = messages.enumerated().map { $0.offset == idx ? updated : $0.element }
                    } else {
                        let newMsg = Message(id: streamId, role: "assistant", provider: c.provider, content: c.delta, expandedFromId: nil, attachmentBase64: nil, attachmentMediaType: nil, attachments: nil, createdAt: nil)
                        messages = messages + [newMsg]
                    }
                    scrollTrigger = UUID()
                }
            case "message":
                let dec = JSONDecoder()
                dec.keyDecodingStrategy = .convertFromSnakeCase
                if let m = try? dec.decode(Message.self, from: data) {
                    let streamId = "streaming-\(m.provider ?? "")"
                    messages = messages.filter { $0.id != streamId } + [m]
                    completedResponseCount += 1
                    if completedResponseCount >= activeProviders.count { isSending = false }
                }
            case "error":
                if let e = try? JSONDecoder().decode(ProviderError.self, from: data) {
                    errorMessage = e.errorCode == "E04" ? String(localized: "error.e04") : codedErrorMessage(e.errorCode)
                } else {
                    errorMessage = codedErrorMessage("E99")
                }
                loadMessages()
            case "done":
                completedResponseCount = activeProviders.count
                isSending = false
                loadMessages()
                // レビュー促進: チャット完了を記録
                appState.recordChatCompletionAndRequestReviewIfNeeded()
                if !didRefreshFreeRemainingForThisSend {
                    didRefreshFreeRemainingForThisSend = true
                    Task { await subscriptionManager.refreshSubscriptionStatus() }
                }
            default:
                break
            }
        }
    }

    private func codedErrorMessage(_ code: String?) -> String {
        let known = ["E01", "E02", "E03", "E05", "E99"]
        let shown = known.first { $0 == code } ?? "E99"
        return String(format: String(localized: "error.coded"), shown)
    }

    /// 1プロバイダー専用GETストリームを読んでイベントごとに processSSEEvent を呼ぶ（2体時は接続を分けて完了順に届ける）
    private func readAndProcessStream(roomId: String, messageId: String, provider: String, token: String) async {
        var comp = URLComponents(string: APIClient.baseURL + "/chat/rooms/\(roomId)/messages/stream")
        comp?.queryItems = [
            URLQueryItem(name: "message_id", value: messageId),
            URLQueryItem(name: "provider", value: provider),
        ]
        guard let url = comp?.url else { return }
        var request = URLRequest(url: url)
        request.allHTTPHeaderFields = APIClient.authHeader(token)
        do {
            let (bytes, _) = try await URLSession.shared.bytes(for: request)
            var buffer = Data()
            for try await byte in bytes {
                buffer.append(byte)
                while let str = String(data: buffer, encoding: .utf8),
                      let range = str.range(of: "\n\n") {
                    let event = String(str[..<range.lowerBound])
                    let rest = String(str[range.upperBound...])
                    buffer = Data(rest.utf8)
                    await processSSEEvent(event)
                }
            }
        } catch {
            await MainActor.run {
                errorMessage = String(localized: "error.stream_failed")
                isSending = false
            }
        }
    }
}

struct MessageRow: View {
    let message: Message
    let palette: AppTheme.Palette
    var maxBubbleWidth: CGFloat
    var onCopy: (() -> Void)?

    var body: some View {
        VStack(alignment: message.role == "user" ? .trailing : .leading, spacing: 6) {
            if message.role == "user" {
                VStack(alignment: .trailing, spacing: 6) {
                    messageBubble(maxWidth: maxBubbleWidth)
                    copyButton
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    providerBadge
                    messageBubble(maxWidth: maxBubbleWidth)
                    copyButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .animation(.easeOut(duration: 0.15), value: message.id)
        .animation(.easeOut(duration: 0.08), value: message.content)
    }

    @ViewBuilder
    private func messageBubble(maxWidth: CGFloat) -> some View {
        VStack(alignment: message.role == "user" ? .trailing : .leading, spacing: 8) {
            ForEach(Array(message.effectiveAttachments.enumerated()), id: \.offset) { _, att in
                if att.mediaType.lowercased().hasPrefix("image/"),
                   let data = Data(base64Encoded: att.base64), let uiImage = UIImage(data: data) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: maxWidth, maxHeight: 200)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.fill")
                            .font(.body)
                            .foregroundStyle(palette.textSecondary)
                        Text(att.filename ?? String(localized: "chat.file"))
                            .font(AppTheme.captionFont)
                            .foregroundStyle(message.role == "user" ? .white : palette.textPrimary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
            if !message.content.isEmpty {
                Text(message.content)
                    .font(AppTheme.bodyFont)
                    .foregroundStyle(message.role == "user" ? .white : palette.textPrimary)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(message.role == "user" ? palette.userBubble : palette.aiBubble)
        .clipShape(bubbleShape)
        .overlay(
            bubbleShape
                .stroke(message.role == "user" ? Color.clear : palette.hairline, lineWidth: 1)
        )
        .frame(maxWidth: maxWidth, alignment: message.role == "user" ? .trailing : .leading)
    }

    private var bubbleShape: UnevenRoundedRectangle {
        let wide = AppTheme.bubbleRadius
        let tight: CGFloat = 6
        if message.role == "user" {
            return UnevenRoundedRectangle(
                topLeadingRadius: wide,
                bottomLeadingRadius: wide,
                bottomTrailingRadius: tight,
                topTrailingRadius: wide,
                style: .continuous
            )
        }
        return UnevenRoundedRectangle(
            topLeadingRadius: wide,
            bottomLeadingRadius: tight,
            bottomTrailingRadius: wide,
            topTrailingRadius: wide,
            style: .continuous
        )
    }

    private func copyContent() {
        let text = message.content.isEmpty ? String(localized: "chat.attachment_only") : message.content
        UIPasteboard.general.string = text
        onCopy?()
    }

    private var copyButton: some View {
        Button {
            copyContent()
        } label: {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.textSecondary)
                .frame(width: 28, height: 28)
                .background(palette.surfaceElevated.opacity(0.7))
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var providerBadge: some View {
        HStack(spacing: 4) {
            Image(systemName: providerIcon)
                .font(.caption2)
            Text(providerLabel)
                .font(AppTheme.captionFont)
        }
        .foregroundStyle(providerColor)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(providerColor.opacity(0.12))
        .clipShape(Capsule())
    }

    private var providerLabel: String {
        switch message.provider {
        case "openai": return "ChatGPT"
        case "gemini": return "Gemini"
        case "grok": return "Grok"
        case "claude": return "Claude"
        default: return message.provider ?? ""
        }
    }

    private var providerIcon: String {
        switch message.provider {
        case "openai": return "sparkles"
        case "gemini": return "bolt.fill"
        case "grok": return "xmark"
        case "claude": return "text.bubble"
        default: return "bubble.left.fill"
        }
    }

    private var providerColor: Color {
        switch message.provider {
        case "openai": return palette.accent
        case "gemini": return Color(hex: "3B82F6")
        case "grok": return Color(hex: "F97316")
        case "claude": return Color(hex: "C4A484")
        default: return palette.accent
        }
    }
}

private struct ChatContentWidthKey: PreferenceKey {
    static var defaultValue: CGFloat { 400 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct MessagesResponse: Codable {
    let messages: [Message]
}

struct EditRoomNameSheet: View {
    @EnvironmentObject var themeManager: ThemeManager
    @State private var name: String
    let onSave: (String) -> Void
    let onCancel: () -> Void

    init(currentName: String, onSave: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        _name = State(initialValue: currentName)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    private var palette: AppTheme.Palette { themeManager.palette }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                TextField(String(localized: "chat.room_name"), text: $name)
                    .textFieldStyle(.plain)
                    .padding(16)
                    .appCard(palette: palette, radius: AppTheme.controlRadius)
                    .padding(.horizontal)
                Spacer()
            }
            .padding(.top, 24)
            .background(palette.background)
            .navigationTitle(String(localized: "chat.edit_room_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.cancel")) { onCancel() }
                        .foregroundStyle(palette.textSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "chat.save")) {
                        onSave(name.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(palette.accent)
                }
            }
        }
    }
}
