import SwiftUI

struct ChatRoomListView: View {
    var onOpenMenu: (() -> Void)?
    @Binding var path: [Room]
    @Binding var showSearchSheet: Bool
    @Binding var roomForFullScreen: Room?
    var isPad: Bool
    var listRefreshTrigger: Int = 0

    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager
    @State private var rooms: [Room] = []
    @State private var showCreateSheet = false
    @State private var isCreatingRoom = false
    @State private var createRoomError: String?
    /// シートを閉じたあとに開くルーム。閉じると同時に遷移すると一覧へ戻されるため、onDismiss で開く
    @State private var roomPendingOpen: Room?
    @State private var isLoading = true
    @State private var roomIdToDelete: String?
    /// 直近の loadRooms 呼び出しだけ反映するための世代管理（ゲスト->ログインの順序逆転対策）
    @State private var roomsFetchGeneration = 0
    /// 削除時にインクリメントし、並行中の loadRooms が古い一覧で上書きしないようにする
    @State private var loadGeneration = 0

    private var palette: AppTheme.Palette { themeManager.palette }

    var body: some View {
        Group {
            if isLoading {
                loadingView
            } else if rooms.isEmpty {
                emptyState
            } else {
                roomList
            }
        }
        .background(palette.background)
        .scrollContentBackground(.hidden)
        .onAppear { loadRooms() }
        .onChange(of: path.count) { oldCount, newCount in
            if newCount < oldCount { loadRooms() }
        }
        .onChange(of: listRefreshTrigger) { _, _ in loadRooms() }
        .onChange(of: appState.authToken) { _, token in
            // authToken が入れ替わったら、ゲスト/ログイン両方の状況でルーム一覧を取り直す
            guard token != nil else { return }
            Task {
                loadRooms()
                // 状態遷移直後はバックエンド反映が遅れることがあるので、1回だけ遅延リトライする
                try? await Task.sleep(nanoseconds: 800_000_000)
                loadRooms()
            }
        }
        .onChange(of: appState.isGuestMode) { _, _ in
            // 状態遷移だけで token が変わらない場合もあるので保険
            Task {
                loadRooms()
                try? await Task.sleep(nanoseconds: 800_000_000)
                loadRooms()
            }
        }
        .onChange(of: appState.sessionRefreshToken) { _, _ in
            Task {
                loadRooms()
                try? await Task.sleep(nanoseconds: 800_000_000)
                loadRooms()
            }
        }
        .sheet(isPresented: $showCreateSheet, onDismiss: {
            guard let room = roomPendingOpen else { return }
            roomPendingOpen = nil
            openRoom(room)
        }) {
            CreateRoomSheet(
                isCreating: isCreatingRoom,
                errorMessage: createRoomError,
                onCreate: { name in
                    Task { await createRoom(name: name) }
                },
                onCancel: {
                    guard !isCreatingRoom else { return }
                    showCreateSheet = false
                }
            )
        }
        .sheet(isPresented: $showSearchSheet) {
            MessageSearchSheet(
                onSelectRoom: { room in
                    showSearchSheet = false
                    if isPad { roomForFullScreen = room } else { path.append(room) }
                },
                onDismiss: { showSearchSheet = false }
            )
            .environmentObject(appState)
            .environmentObject(themeManager)
        }
        .alert(String(localized: "chat.delete_room_title"), isPresented: Binding(
            get: { roomIdToDelete != nil },
            set: { if !$0 { roomIdToDelete = nil } }
        )) {
            Button(String(localized: "common.cancel"), role: .cancel) { roomIdToDelete = nil }
            Button(String(localized: "chat.delete"), role: .destructive) {
                if let id = roomIdToDelete {
                    roomIdToDelete = nil
                    deleteRoom(roomId: id)
                }
            }
        } message: {
            Text(String(localized: "chat.delete_room_message"))
        }
    }

    private var loadingView: some View {
        ProgressView()
            .scaleEffect(1.4)
            .tint(palette.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(width: 76, height: 76)
                .background(palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(palette.hairline, lineWidth: 1)
                )

            Text(String(localized: "chat.empty_title"))
                .font(AppTheme.titleFont)
                .foregroundStyle(palette.textPrimary)
                .multilineTextAlignment(.center)

            Text(String(localized: "chat.empty_subtitle"))
                .font(AppTheme.bodyFont)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)

            Button {
                createRoomError = nil
                showCreateSheet = true
            } label: {
                Label(String(localized: "chat.new_room_title"), systemImage: "plus")
                    .font(AppTheme.headlineFont)
                    .foregroundStyle(palette.background)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .background(palette.accent)
                    .clipShape(Capsule())
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var roomList: some View {
        List {
            ForEach(rooms) { room in
                if isPad {
                    Button {
                        roomForFullScreen = room
                    } label: {
                        roomRowContent(room)
                    }
                    .listRowBackground(palette.surface)
                    .listRowSeparator(.hidden)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            roomIdToDelete = room.id
                        } label: {
                            Label(String(localized: "chat.delete"), systemImage: "trash")
                        }
                    }
                } else {
                    NavigationLink(value: room) {
                        roomRowContent(room)
                    }
                    .listRowBackground(palette.surface)
                    .listRowSeparator(.hidden)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            roomIdToDelete = room.id
                        } label: {
                            Label(String(localized: "chat.delete"), systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Spacer()
                Button {
                    createRoomError = nil
                    showCreateSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.title3.weight(.semibold))
                        .frame(width: 56, height: 56)
                        .background(palette.accent)
                        .foregroundStyle(palette.background)
                        .clipShape(Circle())
                        .shadow(color: palette.accent.opacity(0.28), radius: 10, y: 6)
                }
                .padding(.trailing, 20)
                .padding(.bottom, 8)
            }
        }
        .navigationDestination(for: Room.self) { room in
            ChatView(
                roomId: room.id,
                roomName: room.name,
                initialProviders: room.effectiveProviders,
                initialModels: room.selectedModels ?? [:],
                onRoomUpdated: { loadRooms() }
            )
        }
    }

    private func roomRowContent(_ room: Room) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(width: 44, height: 44)
                .background(palette.accent.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(roomDisplayName(room))
                    .font(AppTheme.headlineFont)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)

                if let created = room.createdAt {
                    Text(String(format: String(localized: "chat.created_on"), formatDate(created)))
                        .font(AppTheme.captionFont)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    private func roomDisplayName(_ room: Room) -> String {
        if let name = room.name, !name.isEmpty {
            return name
        }
        return String(room.id.prefix(8)) + "..."
    }

    private func formatDate(_ iso: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = formatter.date(from: iso)
        if date == nil {
            formatter.formatOptions = [.withInternetDateTime]
            date = formatter.date(from: iso)
        }
        guard let d = date else { return iso }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.locale = Locale.current
        return f.string(from: d)
    }

    private func deleteRoom(roomId: String) {
        guard let token = appState.authToken else { return }
        guard let url = URL(string: APIClient.baseURL + "/chat/rooms/\(roomId)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        req.allHTTPHeaderFields = APIClient.authHeader(token)
        Task {
            do {
                let (_, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                let success = (200 ... 299).contains(code) || code == 404
                await MainActor.run {
                    if success {
                        loadGeneration += 1
                        rooms = rooms.filter { $0.id != roomId }
                    } else {
                        loadRooms()
                    }
                }
            } catch {
                await MainActor.run { loadRooms() }
            }
        }
    }

    private func loadRooms() {
        guard let token = appState.authToken else { return }
        guard let url = URL(string: APIClient.baseURL + "/chat/rooms") else { return }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.allHTTPHeaderFields = APIClient.authHeader(token)

        roomsFetchGeneration += 1
        let fetchGen = roomsFetchGeneration
        let genBeforeLoad = loadGeneration
        if rooms.isEmpty { isLoading = true }
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 401 {
                    await MainActor.run {
                        guard roomsFetchGeneration == fetchGen else { return }
                        isLoading = false
                    }
                    await appState.ensureValidSession()
                    return
                }
                let res = try JSONDecoder().decode(RoomsResponse.self, from: data)
                await MainActor.run {
                    guard roomsFetchGeneration == fetchGen else { return }
                    if loadGeneration == genBeforeLoad {
                        rooms = res.rooms
                    }
                    isLoading = false
                }
            } catch {
                await MainActor.run {
                    guard roomsFetchGeneration == fetchGen else { return }
                    isLoading = false
                }
            }
        }
    }

    private func openRoom(_ room: Room) {
        if isPad {
            roomForFullScreen = room
        } else {
            path.append(room)
        }
    }

    private func createFailureMessage(status: Int, data: Data) -> String {
        let base = String(localized: "chat.create_failed")
        let serverError = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
        if let serverError, !serverError.isEmpty {
            return "\(base)（\(status): \(serverError)）"
        }
        if status > 0 {
            return "\(base)（\(status)）"
        }
        return base
    }

    private func createRoom(name: String) async {
        guard !isCreatingRoom else { return }
        guard let token = appState.authToken else {
            createRoomError = String(localized: "chat.create_failed")
            return
        }
        guard let url = URL(string: APIClient.baseURL + "/chat/rooms") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        var headers = APIClient.authHeader(token)
        headers["Content-Type"] = "application/json"
        req.allHTTPHeaderFields = headers
        req.httpBody = try? JSONEncoder().encode(["name": name])

        isCreatingRoom = true
        createRoomError = nil
        defer { isCreatingRoom = false }

        do {
            var activeToken = token
            var didRenew = false
            while true {
                var attempt = req
                var headers = APIClient.authHeader(activeToken)
                headers["Content-Type"] = "application/json"
                attempt.allHTTPHeaderFields = headers
                let (data, response) = try await URLSession.shared.data(for: attempt)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 401, !didRenew {
                    didRenew = true
                    await appState.ensureValidSession()
                    guard let renewed = appState.authToken else {
                        createRoomError = createFailureMessage(status: status, data: data)
                        return
                    }
                    activeToken = renewed
                    continue
                }
                guard (200 ... 299).contains(status) else {
                    createRoomError = createFailureMessage(status: status, data: data)
                    return
                }
                let room = try JSONDecoder().decode(Room.self, from: data)
                roomsFetchGeneration += 1
                if !rooms.contains(where: { $0.id == room.id }) {
                    rooms.insert(room, at: 0)
                }
                isLoading = false
                roomPendingOpen = room
                showCreateSheet = false
                return
            }
        } catch {
            createRoomError = String(localized: "chat.create_failed")
        }
    }
}

struct CreateRoomSheet: View {
    @EnvironmentObject var themeManager: ThemeManager
    @State private var roomName = ""
    let isCreating: Bool
    let errorMessage: String?
    let onCreate: (String) -> Void
    let onCancel: () -> Void

    private var palette: AppTheme.Palette { themeManager.palette }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                TextField(String(localized: "chat.room_name"), text: $roomName)
                    .textFieldStyle(.plain)
                    .submitLabel(.done)
                    .padding(16)
                    .appCard(palette: palette, radius: AppTheme.controlRadius)
                    .onSubmit(submit)

                if let errorMessage {
                    Text(errorMessage)
                        .font(AppTheme.captionFont)
                        .foregroundStyle(palette.errorRed)
                }

                Button(action: submit) {
                    HStack {
                        if isCreating {
                            ProgressView()
                                .tint(palette.background)
                        } else {
                            Text(String(localized: "chat.create"))
                                .font(AppTheme.headlineFont)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(palette.accent)
                    .foregroundStyle(palette.background)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.controlRadius, style: .continuous))
                }
                .disabled(isCreating)

                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .background(palette.background)
            .navigationTitle(String(localized: "chat.new_room_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.cancel")) { onCancel() }
                        .foregroundStyle(palette.textSecondary)
                        .disabled(isCreating)
                }
            }
            .interactiveDismissDisabled(isCreating)
        }
    }

    private func submit() {
        guard !isCreating else { return }
        onCreate(roomName.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

struct RoomsResponse: Codable {
    let rooms: [Room]
}

// MARK: - メッセージ検索

struct MessageSearchSheet: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager
    @State private var query = ""
    @State private var results: [MessageSearchResult] = []
    @State private var isSearching = false
    let onSelectRoom: (Room) -> Void
    let onDismiss: () -> Void

    private var palette: AppTheme.Palette { themeManager.palette }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(palette.textSecondary)
                    TextField(String(localized: "search.placeholder"), text: $query)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .onSubmit { runSearch() }
                }
                .padding(14)
                .appCard(palette: palette, radius: AppTheme.controlRadius)
                .padding(.horizontal)

                if isSearching {
                    ProgressView()
                        .padding(.top, 24)
                } else if results.isEmpty && !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(String(localized: "search.no_results"))
                        .font(AppTheme.bodyFont)
                        .foregroundStyle(palette.textSecondary)
                        .padding(.top, 24)
                } else {
                    List {
                        ForEach(results) { r in
                            Button {
                                let room = Room(
                                    id: r.roomId,
                                    name: r.roomName,
                                    selectedProviders: nil,
                                    createdAt: r.createdAt
                                )
                                onSelectRoom(room)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(roomDisplayName(r.roomName, id: r.roomId))
                                            .font(AppTheme.captionFont)
                                            .foregroundStyle(palette.accent)
                                        Spacer()
                                        if let created = r.createdAt {
                                            Text(formatDate(created))
                                                .font(AppTheme.captionFont)
                                                .foregroundStyle(palette.textSecondary)
                                        }
                                    }
                                    highlightedText(content: r.content, query: query, baseColor: palette.textPrimary, highlightColor: palette.accent)
                                        .font(AppTheme.bodyFont)
                                        .lineLimit(3)
                                }
                                .padding(.vertical, 4)
                            }
                            .listRowBackground(palette.surface)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 16)
            .background(palette.background)
            .navigationTitle(String(localized: "search.nav_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "common.close")) { onDismiss() }
                        .foregroundStyle(palette.textPrimary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "common.search")) { runSearch() }
                        .fontWeight(.semibold)
                        .foregroundStyle(palette.accent)
                }
            }
            .onAppear {
                if !query.isEmpty { runSearch() }
            }
        }
    }

    private func roomDisplayName(_ name: String, id: String) -> String {
        if !name.isEmpty { return name }
        return String(id.prefix(8)) + "..."
    }

    private func formatDate(_ iso: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = formatter.date(from: iso)
        if date == nil {
            formatter.formatOptions = [.withInternetDateTime]
            date = formatter.date(from: iso)
        }
        guard let d = date else { return iso }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.locale = Locale.current
        return f.string(from: d)
    }

    /// 検索語に色をつけて目立たせる（大文字小文字区別なし）。iOS 26 の Text + 非推奨を避けて AttributedString を使用。
    private func highlightedText(content: String, query: String, baseColor: Color, highlightColor: Color) -> Text {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return Text(content) }
        var segments: [(String, Bool)] = []
        var remaining = content
        while let range = remaining.range(of: q, options: .caseInsensitive) {
            let before = String(remaining[..<range.lowerBound])
            let match = String(remaining[range])
            if !before.isEmpty { segments.append((before, false)) }
            if !match.isEmpty { segments.append((match, true)) }
            remaining = String(remaining[range.upperBound...])
        }
        if !remaining.isEmpty { segments.append((remaining, false)) }
        guard !segments.isEmpty else { return Text(content) }
        var result = AttributedString()
        for (str, isMatch) in segments {
            var segment = AttributedString(str)
            if isMatch {
                segment.foregroundColor = highlightColor
                segment.backgroundColor = highlightColor.opacity(0.35)
                segment.font = .body.weight(.bold)
            }
            result.append(segment)
        }
        return Text(result)
    }

    private func runSearch() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, let token = appState.authToken else {
            results = []
            return
        }
        guard let url = URL(string: APIClient.baseURL + "/chat/search?q=" + q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!) else { return }
        var req = URLRequest(url: url)
        req.allHTTPHeaderFields = APIClient.authHeader(token)
        isSearching = true
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(for: req)
                let res = try JSONDecoder().decode(MessageSearchResponse.self, from: data)
                await MainActor.run {
                    results = res.results
                    isSearching = false
                }
            } catch {
                await MainActor.run {
                    results = []
                    isSearching = false
                }
            }
        }
    }
}
