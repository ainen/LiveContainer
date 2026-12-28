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

        init(direct: DirectAsset, verifiedRelease: Release?, verifiedAsset: Asset?) {
            selection = Selection(repository: direct.repository.sourceURL.absoluteString,
                                  asset: direct.filename, tag: verifiedRelease?.tag_name ?? "",
                                  publishedAt: verifiedRelease?.published_at)
            integrity = verifiedAsset?.integrity ?? Integrity(publishedDigest: nil)
        }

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
        var installedVersion: String? = nil

        func isUpdate(_ release: Release, asset: Asset) -> Bool {
            selection.asset == asset.name && isNewerRelease(release)
        }

        func matchingAsset(in release: Release) -> Asset? {
            if let exact = release.assets.first(where: { $0.name == selection.asset }) { return exact }
            let matches = release.assets.filter { asset in
                matchesVariant(filename: asset.name, tag: release.tag_name)
            }
            return matches.count == 1 ? matches.first : nil
        }

        func matchesVariant(filename: String, tag: String) -> Bool {
            if selection.asset == filename { return true }
            let previousTag = selection.tag.isEmpty ? installedVersion ?? "" : selection.tag
            guard let previous = Self.versionedFilenameKey(selection.asset, tag: previousTag),
                  let next = Self.versionedFilenameKey(filename, tag: tag) else { return false }
            return previous == next
        }

        private static func versionedFilenameKey(_ filename: String, tag: String) -> [String]? {
            // Compare only the release's numeric token, not vendor names or
            // variant suffixes. Never assume single-file releases are the same app.
            let version = tag.lowercased().hasPrefix("v") ? String(tag.dropFirst()) : tag
            guard version.range(of: #"^[0-9]+(?:\.[0-9]+){1,3}$"#, options: .regularExpression) != nil else { return nil }
            let escaped = NSRegularExpression.escapedPattern(for: version)
            let pattern = #"(?<![A-Za-z0-9])(?<![0-9]\.)(?:[vV])?"# + escaped + #"(?![A-Za-z0-9]|\.[0-9])"#
            guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
            let matches = expression.matches(in: filename, range: NSRange(filename.startIndex..., in: filename))
            guard matches.count == 1, let range = Range(matches[0].range, in: filename) else { return nil }
            // Keep both sides and the separator placement intact. A Watch or
            // tvOS variant must not take over an iPhone install.
            return [String(filename[..<range.lowerBound]), String(filename[range.upperBound...])]
        }

        func isUpdate(_ release: Release, asset: Asset, installed: InstalledApp?) -> Bool {
            guard let installed, installed.id == bundleIdentifier, matchingAsset(in: release) == asset else { return false }
            // Only compare versions if this source's tags agree with its known
            // packaged version, or the user linked an untracked install.
            let comparable = selection.tag.isEmpty || installedVersion == nil
                || Self.compareVersions(selection.tag, installedVersion ?? "") == .orderedSame
            if comparable, let checked = Self.compareVersions(release.tag_name, installed.version) {
                return checked == .orderedDescending
            }
            return installedVersion == installed.version && isNewerRelease(release)
        }

        static func compareVersions(_ tag: String, _ installed: String) -> ComparisonResult? {
            let tag = tag.lowercased()
            let release = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            func components(_ version: String) -> [Int]? {
                let parts = version.split(separator: ".", omittingEmptySubsequences: false)
                guard (1...4).contains(parts.count), parts.allSatisfy({
                    !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
                }) else { return nil }
                let values = parts.compactMap { Int($0) }
                guard values.count == parts.count else { return nil }
                return values + Array(repeating: 0, count: 4 - values.count)
            }
            guard let a = components(release), let b = components(installed) else { return nil }
            if a == b { return .orderedSame }
            return a.lexicographicallyPrecedes(b) ? .orderedAscending : .orderedDescending
        }

        private func isNewerRelease(_ release: Release) -> Bool {
            guard selection.tag != release.tag_name,
                  let previous = selection.publishedAt, let latest = release.published_at else { return false }
            return latest > previous
        }
    }

    struct InstalledApp: Codable, Equatable, Identifiable {
        let id: String
        let name: String
        let version: String
    }

    static let requestInstalledApps = Notification.Name("LCGitSourceRequestInstalledApps")
    static let installedAppsResponse = Notification.Name("LCGitSourceInstalledAppsResponse")

    static func receipts(from data: Data) -> [String: Receipt] {
        (try? JSONDecoder().decode([String: Receipt].self, from: data)) ?? [:]
    }

    static func record(_ selection: Selection, bundleIdentifier: String, installedVersion: String? = nil, defaults: UserDefaults = .standard) {
        var entries = receipts(from: defaults.data(forKey: receiptsKey) ?? Data())
        entries[selection.repository] = Receipt(selection: selection, bundleIdentifier: bundleIdentifier, installedVersion: installedVersion)
        if let encoded = try? JSONEncoder().encode(entries) {
            defaults.set(encoded, forKey: receiptsKey)
        }
    }

    static func expectedBundle(for selection: Selection, defaults: UserDefaults = .standard) -> String? {
        let entries = receipts(from: defaults.data(forKey: receiptsKey) ?? Data())
        guard let prior = entries[selection.repository],
              prior.matchesVariant(filename: selection.asset, tag: selection.tag) else { return nil }
        return prior.bundleIdentifier
    }
}
