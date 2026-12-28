import SwiftUI

struct GitHubTokenSettingsView: View {
    @State private var token = ""
    @State private var isSaved = GitHubTokenStore.read() != nil
    @State private var error: String?
    @FocusState private var tokenFocused: Bool
    @State private var confirmRemoval = false

    var body: some View {
        Form {
            Section {
                Link(destination: GitHubTokenStore.createURL) {
                    Label("Create a GitHub Token", systemImage: "arrow.up.right")
                }
                Text("Name it LiveContainer, set an expiration, and choose Public repositories (read-only). Leave extra permissions off.")
                Text("Generate and copy the token, then paste it below.")
            } header: {
                Text("Get a fine-grained token")
            }

            Section {
                LabeledContentCompat(label: "Status", value: isSaved ? "Token saved" : "Not set")
                SecureField(isSaved ? "Paste a replacement token" : "Paste your token", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($tokenFocused)
                    .submitLabel(.done)
                    .onSubmit(save)
                Button("Save Token", action: save)
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if isSaved {
                    Button("Remove Token", role: .destructive) {
                        confirmRemoval = true
                    }
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
            } footer: {
                Text("Optional. A token raises GitHub’s request limit, but limits still apply. It stays in this device’s Keychain and is sent only to GitHub’s API.")
            }
        }
        .navigationTitle("GitHub Token")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Remove Token?", isPresented: $confirmRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove Token", role: .destructive, action: remove)
        } message: {
            Text("LiveContainer will use GitHub’s lower, unauthenticated request limit. This won’t revoke the token on GitHub.")
        }
        .onDisappear { token = "" }
    }

    private func save() {
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try GitHubTokenStore.save(token)
            tokenFocused = false
            token = ""
            isSaved = true
            self.error = nil
        } catch GitHubTokenStore.StorageError.invalid {
            self.error = "Paste a fine-grained GitHub token that starts with github_pat_."
        } catch {
            self.error = "Couldn’t save to the Keychain. Your previous token, if any, was kept."
        }
    }

    private func remove() {
        do {
            try GitHubTokenStore.remove()
            tokenFocused = false
            token = ""
            isSaved = false
            self.error = nil
        } catch {
            self.error = "Couldn’t remove the saved token. Try again."
        }
    }
}

private struct LabeledContentCompat: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }
}
