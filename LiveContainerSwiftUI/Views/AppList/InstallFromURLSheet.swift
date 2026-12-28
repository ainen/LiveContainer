import SwiftUI
import UIKit

struct InstallFromURLSheet: View {
    enum Choice {
        case direct(String)
        case manifest(String)
        case github(GitHubReleaseImport.Repository, GitHubReleaseImport.Release, GitHubReleaseImport.Asset, addSource: Bool)
    }

    private struct GitHubResult {
        let repository: GitHubReleaseImport.Repository
        let release: GitHubReleaseImport.Release
        let isSavedSource: Bool
    }

    let onCancel: () -> Void
    let onInstall: (Choice) -> Void

    @State private var address = ""
    @State private var errorMessage: String?
    @State private var github: GitHubResult?
    @State private var selected: GitHubReleaseImport.Asset?
    @State private var addToSources = false
    @State private var lookup: Task<Void, Never>?
    @FocusState private var addressFocused: Bool

    var body: some View {
        if #available(iOS 16, *) {
            NavigationStack { content }
        } else {
            NavigationView { content }
                .navigationViewStyle(.stack)
        }
    }

    private var content: some View {
        Form {
            if let github {
                githubOptions(github)
            } else {
                Section {
                    TextField("IPA or Git repository URL", text: $address)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($addressFocused)
                        .disabled(lookup != nil)
                        .onChange(of: address) { _ in errorMessage = nil }
                        .onSubmit(primaryAction)
                } footer: {
                    Text("Paste a direct IPA link or a public repo URL from GitHub or GitLab.")
                }
            }
            if lookup != nil {
                Section { ProgressView("Looking up releases…") }
            }
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
        }
        .navigationTitle("lc.appList.installFromUrl".loc)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("lc.common.cancel".loc, role: .cancel, action: onCancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(primaryTitle, action: primaryAction)
                    .disabled(primaryDisabled)
            }
        }
        .onAppear { if github == nil { addressFocused = true } }
        .onDisappear { lookup?.cancel() }
    }

    private var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var primaryTitle: String {
        if github == nil, case .repository = GitHubReleaseImport.installTarget(for: trimmedAddress) {
            return "lc.common.continue".loc
        }
        return "lc.common.install".loc
    }

    private var primaryDisabled: Bool {
        lookup != nil || (github == nil ? trimmedAddress.isEmpty : selected == nil)
    }

    @ViewBuilder
    private func githubOptions(_ result: GitHubResult) -> some View {
        Section {
            ForEach(result.release.assets, id: \.name) { asset in
                Button {
                    selected = asset
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: Self.wrappedFilename(asset.name))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(minWidth: 24, alignment: .trailing)
                            .opacity(selected == asset ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: asset.name))
                .accessibilityAddTraits(selected == asset ? .isSelected : [])
            }
        } header: {
            Text(verbatim: "\(result.repository.displayName(publishedName: nil)) · \(result.release.tag_name)")
                .lineLimit(2)
        }
        Section {
            if result.isSavedSource {
                Label("Already in Sources", systemImage: "checkmark")
                    .foregroundStyle(.secondary)
            } else {
                Toggle("Add to Sources", isOn: $addToSources)
            }
            Button("Edit URL") {
                github = nil
                selected = nil
                addToSources = false
                addressFocused = true
            }
        }
    }

    private func primaryAction() {
        guard !primaryDisabled else { return }
        if let github, let selected {
            onInstall(.github(github.repository, github.release, selected, addSource: github.isSavedSource || addToSources))
            return
        }
        let input = trimmedAddress
        guard let url = URL(string: input), url.scheme != nil else {
            errorMessage = "lc.appList.urlInvalidError".loc
            return
        }
        addressFocused = false
        errorMessage = nil
        switch GitHubReleaseImport.installTarget(for: input) {
        case .direct:
            onInstall(.direct(input))
        case .manifest:
            onInstall(.manifest(input))
        case .repository(let repository):
            lookup = Task { @MainActor in
                defer { lookup = nil }
                do {
                    let release = try await GitHubReleaseImport.load(repository)
                    guard !Task.isCancelled else { return }
                    github = GitHubResult(repository: repository, release: release,
                                         isSavedSource: GitHubReleaseImport.isSaved(repository))
                    selected = release.assets.count == 1 ? release.assets.first : nil
                } catch {
                    guard !Task.isCancelled else { return }
                    switch error {
                    case GitHubReleaseImport.LookupError.notFound:
                        errorMessage = "No published release was found. Check that the repository is public."
                    case GitHubReleaseImport.LookupError.rateLimited:
                        errorMessage = "\(repository.provider.name) rate limit reached. Try again later or add a token in Settings → Git Sources."
                    case GitHubReleaseImport.LookupError.unauthorized:
                        errorMessage = "\(repository.provider.name) rejected the token. Replace or remove it in Settings → Git Sources."
                    case GitHubReleaseImport.LookupError.noIPA: errorMessage = "lc.appList.github.noIPA".loc
                    default: errorMessage = "Couldn’t load the release. Check your connection and try again."
                    }
                }
            }
        }
    }

    // The displayed string can break at separators; the asset name stays unchanged.
    static func wrappedFilename(_ filename: String) -> String {
        filename.reduce(into: "") { output, character in
            output.append(character)
            if "._-".contains(character) { output.append("\u{200B}") }
        }
    }
}

final class InstallFromURLSheetController: UIHostingController<InstallFromURLSheet> {
    private var isFinishing = false

    init(onInstall: @escaping (InstallFromURLSheet.Choice) -> Void) {
        super.init(rootView: InstallFromURLSheet(onCancel: {}, onInstall: { _ in }))
        rootView = InstallFromURLSheet(onCancel: { [weak self] in self?.dismiss(animated: true) },
                                      onInstall: { [weak self] choice in
            guard let self, !self.isFinishing else { return }
            self.isFinishing = true
            self.dismiss(animated: true) { onInstall(choice) }
        })
        modalPresentationStyle = .pageSheet
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) { fatalError("init(coder:) is unavailable") }
}
