import Foundation

extension GitReleaseImport {
    static let sourceURLsKey = "LCAltStoreSourceURLs"
    // Keep these defaults keys and notification name stable for existing installs.
    static let sourceAdded = Notification.Name("LCGitHubSourceAdded")

    static func isSaved(_ repository: Repository, defaults: UserDefaults = .standard) -> Bool {
        let addresses = defaults.stringArray(forKey: sourceURLsKey) ?? []
        return addresses.contains { address in
            (try? Repository(address))?.sourceURL == repository.sourceURL
        }
    }

    @discardableResult
    static func saveSource(_ repository: Repository, defaults: UserDefaults = .standard) -> Bool {
        guard !isSaved(repository, defaults: defaults) else { return false }
        var addresses = defaults.stringArray(forKey: sourceURLsKey) ?? []
        addresses.append(repository.sourceURL.absoluteString)
        defaults.set(addresses, forKey: sourceURLsKey)
        NotificationCenter.default.post(name: sourceAdded, object: repository.sourceURL)
        return true
    }

    static let receiptsKey = "LCGitHubSourceReceipts"

    struct Selection: Codable, Equatable {
        let repository: String
        let asset: String
        let tag: String
        let publishedAt: Date?
    }

    /// Codable because the Sources add-on and app compile the shared code into separate modules.
    struct InstallContext: Codable, Equatable {
        static let notificationKey = "gitReleaseInstallContext"

        let selection: Selection?
        let integrity: Integrity

        init(repository: Repository, release: Release, asset: Asset, trackSource: Bool) {
            selection = trackSource ? Selection(repository: repository.sourceURL.absoluteString,
                                                asset: asset.name, tag: release.tag_name,
                                                publishedAt: release.published_at) : nil
            integrity = asset.integrity
        }
    }

    struct Receipt: Codable, Equatable {
        let selection: Selection
        let bundleIdentifier: String

        func isUpdate(_ release: Release, asset: Asset) -> Bool {
            guard selection.asset == asset.name, selection.tag != release.tag_name,
                  let previous = selection.publishedAt, let latest = release.published_at else { return false }
            return latest > previous
        }
    }

    static func receipts(from data: Data) -> [String: Receipt] {
        (try? JSONDecoder().decode([String: Receipt].self, from: data)) ?? [:]
    }

    static func record(_ selection: Selection, bundleIdentifier: String, defaults: UserDefaults = .standard) {
        var entries = receipts(from: defaults.data(forKey: receiptsKey) ?? Data())
        entries[selection.repository] = Receipt(selection: selection, bundleIdentifier: bundleIdentifier)
        if let encoded = try? JSONEncoder().encode(entries) {
            defaults.set(encoded, forKey: receiptsKey)
        }
    }

    static func expectedBundle(for selection: Selection, defaults: UserDefaults = .standard) -> String? {
        let entries = receipts(from: defaults.data(forKey: receiptsKey) ?? Data())
        guard let prior = entries[selection.repository], prior.selection.asset == selection.asset else { return nil }
        return prior.bundleIdentifier
    }
}
