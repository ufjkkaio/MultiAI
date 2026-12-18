import SwiftUI

private enum PersonalizeField: Hashable {
    case profile
    case responseStyle
}

struct PersonalizeView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: PersonalizeField?
    @State private var profile = ""
    @State private var responseStyle = ""
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var saveMessage: String?

    private var palette: AppTheme.Palette { themeManager.palette }

    var body: some View {
        Form {
            Section {
                TextField(String(localized: "personalize.profile_placeholder"), text: $profile, axis: .vertical)
                    .lineLimit(3...8)
                    .foregroundStyle(palette.textPrimary)
                    .focused($focusedField, equals: .profile)
            } header: {
                Text(String(localized: "personalize.profile"))
            } footer: {
                Text(String(localized: "personalize.profile_hint"))
                    .foregroundStyle(palette.textSecondary)
            }
            .listRowBackground(palette.surface)

            Section {
                TextField(String(localized: "personalize.response_placeholder"), text: $responseStyle, axis: .vertical)
                    .lineLimit(3...8)
                    .foregroundStyle(palette.textPrimary)
                    .focused($focusedField, equals: .responseStyle)
            } header: {
                Text(String(localized: "personalize.response_style"))
            } footer: {
                Text(String(localized: "personalize.response_style_hint"))
                    .foregroundStyle(palette.textSecondary)
            }
            .listRowBackground(palette.surface)

            if let msg = saveMessage {
                Section {
                    Text(msg)
                        .font(AppTheme.captionFont)
                        .foregroundStyle(palette.successGreen)
                }
                .listRowBackground(palette.surface)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.background)
        .scrollDismissesKeyboard(.immediately)
        .contentShape(Rectangle())
        .onTapGesture {
            focusedField = nil
        }
        .navigationTitle(String(localized: "personalize.nav_title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(String(localized: "chat.save")) {
                    savePreferences()
                }
                .fontWeight(.semibold)
                .foregroundStyle(palette.accent)
                .disabled(isSaving)
            }
        }
        .onAppear {
            loadPreferences()
        }
    }

    private func loadPreferences() {
        guard let token = appState.authToken else { return }
        guard let url = URL(string: APIClient.baseURL + "/user/preferences") else { return }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.allHTTPHeaderFields = APIClient.authHeader(token)

        isLoading = true
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(for: req)
                let res = try JSONDecoder().decode(PreferencesResponse.self, from: data)
                await MainActor.run {
                    profile = res.profile ?? ""
                    responseStyle = res.responseStyle ?? ""
                    isLoading = false
                }
            } catch {
                await MainActor.run { isLoading = false }
            }
        }
    }

    private func savePreferences() {
        guard let token = appState.authToken else { return }
        guard let url = URL(string: APIClient.baseURL + "/user/preferences") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.allHTTPHeaderFields = APIClient.authHeader(token)
        struct Body: Encodable {
            let profile: String
            let response_style: String
        }
        req.httpBody = try? JSONEncoder().encode(Body(profile: profile, response_style: responseStyle))

        isSaving = true
        saveMessage = nil
        Task {
            do {
                _ = try await URLSession.shared.data(for: req)
                await MainActor.run {
                    isSaving = false
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    isSaving = false
                    saveMessage = String(localized: "error.save_failed")
                }
            }
        }
    }
}

struct PreferencesResponse: Codable {
    let profile: String?
    let responseStyle: String?
    enum CodingKeys: String, CodingKey {
        case profile
        case responseStyle = "response_style"
    }
}
