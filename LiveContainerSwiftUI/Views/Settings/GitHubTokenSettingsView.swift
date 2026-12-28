import SwiftUI
import UIKit

struct GitHubTokenSettingsView: View {
    @State private var token = ""
    @State private var isSaved = false
    @State private var error: String?
    @FocusState private var tokenFocused: Bool
    @State private var confirmRemoval = false

    var body: some View {
        ScrollViewReader { scroll in
            Form {
                Section {
                    HStack(spacing: 12) {
                        SecureField(isSaved ? "Replacement token" : "Paste your token", text: $token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($tokenFocused)
                            .submitLabel(.done)
                            .onSubmit(save)
                            .frame(maxWidth: .infinity)
                        pasteButton
                    }
                    .id("token-entry")
                    Button("Save Token", action: save)
                        .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let error {
                        Text(error).foregroundStyle(.red)
                    }
                } header: {
                    Text(isSaved ? "Token saved" : "No token saved")
                } footer: {
                    Text("Optional. Raises GitHub’s request limit. Stored on this device and sent only to GitHub’s API.")
                }

                Section {
                    Link(destination: GitHubTokenStore.createURL) {
                        Label("Create a GitHub Token", systemImage: "arrow.up.right")
                    }
                } header: {
                    Text("Get a fine-grained token")
                } footer: {
                    Text("Set an expiration, choose Public repositories (read-only), and leave extra permissions off. Generate the token, then copy and paste it above.")
                }

                if isSaved {
                    Section {
                        Button("Remove Token", role: .destructive) {
                            tokenFocused = false
                            confirmRemoval = true
                        }
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                if tokenFocused {
                    withAnimation { scroll.scrollTo("token-entry", anchor: .top) }
                }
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
        .onAppear { refreshSavedStatus() }
        .onDisappear { token = "" }
    }

    @ViewBuilder
    private var pasteButton: some View {
        if #available(iOS 16, *) {
            PasteButton(payloadType: String.self) { values in
                if let value = values.first { paste(value) }
            }
            .labelStyle(.iconOnly)
            .accessibilityLabel("Paste Token")
            .fixedSize()
        } else {
            Button {
                if let value = UIPasteboard.general.string { paste(value) }
            } label: {
                Label("Paste Token", systemImage: "clipboard")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Paste Token")
        }
    }

    private func paste(_ value: String) {
        token = value.trimmingCharacters(in: .whitespacesAndNewlines)
        error = nil
    }

    private func refreshSavedStatus() {
        isSaved = GitHubTokenStore.read() != nil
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
