import SwiftUI
import UIKit

struct GitHubIPAPicker: View {
    let repository: String
    let release: GitHubReleaseImport.Release
    let isSavedSource: Bool
    let onCancel: () -> Void
    let onInstall: (GitHubReleaseImport.Asset, Bool) -> Void

    @State private var selected: GitHubReleaseImport.Asset?
    @State private var addToSources = false

    init(repository: String, release: GitHubReleaseImport.Release, isSavedSource: Bool,
         onCancel: @escaping () -> Void, onInstall: @escaping (GitHubReleaseImport.Asset, Bool) -> Void) {
        self.repository = repository
        self.release = release
        self.isSavedSource = isSavedSource
        self.onCancel = onCancel
        self.onInstall = onInstall
        _selected = State(initialValue: release.assets.count == 1 ? release.assets.first : nil)
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    ForEach(release.assets, id: \.name) { asset in
                        Button {
                            selected = asset
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(verbatim: Self.wrappedFilename(asset.name))
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: selected == asset ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected == asset ? Color.accentColor : Color.secondary)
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
                    Text(verbatim: "\(repository) · \(release.tag_name)")
                        .lineLimit(2)
                }
                Section {
                    if isSavedSource {
                        Label("Already in Sources", systemImage: "checkmark")
                            .foregroundStyle(.secondary)
                    } else {
                        Toggle("Also add to Sources", isOn: $addToSources)
                    }
                }
            }
            .navigationTitle("lc.appList.github.chooseIPA".loc)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("lc.common.cancel".loc, action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("lc.common.install".loc) {
                        if let selected {
                            onInstall(selected, isSavedSource || addToSources)
                        }
                    }
                    .disabled(selected == nil)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    // Permit line breaks without changing the asset name handed to the importer.
    static func wrappedFilename(_ filename: String) -> String {
        filename.reduce(into: "") { output, character in
            output.append(character)
            if "._-".contains(character) { output.append("\u{200B}") }
        }
    }
}

final class GitHubIPAPickerController: UIHostingController<GitHubIPAPicker> {
    private var isFinishing = false

    init(repository: String, release: GitHubReleaseImport.Release, isSavedSource: Bool,
         onInstall: @escaping (GitHubReleaseImport.Asset, Bool) -> Void) {
        super.init(rootView: GitHubIPAPicker(repository: repository, release: release,
                                           isSavedSource: isSavedSource, onCancel: {}, onInstall: { _, _ in }))
        rootView = GitHubIPAPicker(repository: repository, release: release, isSavedSource: isSavedSource,
                                 onCancel: { [weak self] in self?.dismiss(animated: true) },
                                 onInstall: { [weak self] asset, saveSource in
            guard let self, !self.isFinishing else { return }
            self.isFinishing = true
            self.dismiss(animated: true) { onInstall(asset, saveSource) }
        })
        modalPresentationStyle = .pageSheet
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) { fatalError("init(coder:) is unavailable") }
}
