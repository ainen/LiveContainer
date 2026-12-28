import Foundation
import Security
import CryptoKit

enum GitHubReleaseImport {
    enum LookupError: Error {
        case invalidRepository, notFound, rateLimited, unauthorized, unavailable, noIPA
    }

    struct Repository {
        let owner: String
        let name: String

        init(_ input: String) throws {
            guard let parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
                  parts.scheme?.lowercased() == "https", parts.host?.lowercased() == "github.com",
                  parts.user == nil, parts.password == nil, parts.port == nil,
                  parts.query == nil, parts.fragment == nil else {
                throw LookupError.invalidRepository
            }
            var path = Array(parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false))
            if path.last == "" { path.removeLast() }
            guard path.count >= 3, path[0].isEmpty else { throw LookupError.invalidRepository }
            if path.count == 4, path[3] == "releases" { path.removeLast() }
            guard path.count == 3 else { throw LookupError.invalidRepository }
            let owner = String(path[1])
            var name = String(path[2])
            if name.hasSuffix(".git") { name = String(name.dropLast(4)) }
            guard owner.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]*$"#, options: .regularExpression) != nil,
                  name.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil,
                  name != ".", name != ".." else { throw LookupError.invalidRepository }
            self.owner = owner
            self.name = name
        }

        var slug: String { "\(owner)/\(name)" }

        func displayName(publishedName: String?) -> String {
            let title = publishedName ?? name
            // Keep the developer’s casing; strip a trailing platform qualifier.
            let clean = title.replacingOccurrences(of: #"[-_. ]+iOS$"#, with: "",
                                                   options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: #"[-_]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? title : clean
        }

        var sourceURL: URL { URL(string: "https://github.com/\(slug.lowercased())")! }

        var request: URLRequest {
            // Both path components are validated before this URL is constructed.
            let url = URL(string: "https://api.github.com/repos/\(slug)/releases/latest")!
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            return request
        }
    }

    enum InstallTarget {
        case repository(Repository), manifest, direct
    }

    static func installTarget(for address: String) -> InstallTarget {
        if let repository = try? Repository(address) { return .repository(repository) }
        if URLComponents(string: address)?.scheme?.lowercased() == "itms-services" { return .manifest }
        return .direct
    }

    struct Presentation: Hashable {
        let repositoryName: String?
        let summary: String?
        let icon: URL?
        let publisher: String?
    }

    private struct RepositoryDetails: Decodable {
        struct Owner: Decodable {
            let login: String
            let avatar_url: URL?
        }
        let name: String
        let description: String?
        let owner: Owner
    }

    private struct RepositoryFile: Decodable {
        let name: String
        let download_url: URL?
    }

    // Metadata is optional and never blocks loading the release or changing sources.
    static func loadPresentation(_ repository: Repository, session: URLSession = GitHubAPI.session) async -> Presentation {
        let api = URL(string: "https://api.github.com/repos/\(repository.slug)")!
        async let details = metadata(RepositoryDetails.self, from: api, session: session)
        async let files = metadata([RepositoryFile].self, from: api.appendingPathComponent("contents/app"), session: session)
        let (repo, entries) = await (details, files)
        let names = ["AppIcon60x60@3x.png", "AppIcon60x60@2x.png", "AppIcon.png", "icon.png"]
        let prefix = "/\(repository.slug.lowercased())/"
        let appIcon = names.lazy.compactMap { name in
            entries?.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.download_url
        }.first { url in
            url.scheme == "https" && url.host == "raw.githubusercontent.com"
                && url.path.lowercased().hasPrefix(prefix)
        }
        let avatar = repo?.owner.avatar_url.flatMap { url in
            url.scheme == "https" && url.host == "avatars.githubusercontent.com" ? url : nil
        }
        return Presentation(repositoryName: repo?.name, summary: sourceSummary(repo?.description),
                            icon: appIcon ?? avatar, publisher: repo?.owner.login)
    }

    static func sourceSummary(_ description: String?) -> String? {
        guard let description else { return nil }
        let summary = description.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return summary.isEmpty ? nil : summary
    }

    private static func metadata<T: Decodable>(_ type: T.Type, from url: URL, session: URLSession) async -> T? {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await GitHubAPI.data(for: request, session: session),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    struct Asset: Decodable, Hashable {
        let name: String
        let state: String
        let browser_download_url: URL
        let digest: String?

        init(name: String, state: String, browser_download_url: URL, digest: String? = nil) {
            self.name = name
            self.state = state
            self.browser_download_url = browser_download_url
            self.digest = digest
        }

        var integrity: Integrity { Integrity(publishedDigest: digest) }
    }

    struct Integrity: Codable, Equatable {
        let publishedDigest: String?

        enum Requirement: Equatable {
            case missing, sha256(String), invalid
        }

        enum VerificationError: Error {
            case mismatch
        }

        var requirement: Requirement {
            guard let publishedDigest else { return .missing }
            let normalized = publishedDigest.lowercased()
            guard normalized.hasPrefix("sha256:") else { return .invalid }
            let hex = String(normalized.dropFirst(7))
            guard hex.utf8.count == 64, hex.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                return .invalid
            }
            return .sha256(hex)
        }

        static func verify(file: URL, expectedSHA256: String) throws {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hasher = SHA256()
            while let bytes = try handle.read(upToCount: 1_048_576), !bytes.isEmpty {
                try Task.checkCancellation()
                hasher.update(data: bytes)
            }
            let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard actual == expectedSHA256 else { throw VerificationError.mismatch }
        }
    }

    struct Release: Decodable, Hashable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
        let published_at: Date?
    }


    static let sourceURLsKey = "LCAltStoreSourceURLs"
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

    static func load(_ repository: Repository, session: URLSession = GitHubAPI.session) async throws -> Release {
        let (data, response) = try await GitHubAPI.data(for: repository.request, session: session)
        guard let http = response as? HTTPURLResponse else { throw LookupError.unavailable }
        return try decode(data, response: http, repository: repository)
    }

    static func decode(_ data: Data, response: HTTPURLResponse, repository: Repository) throws -> Release {
        switch response.statusCode {
        case 200: break
        case 401: throw LookupError.unauthorized
        case 404: throw LookupError.notFound
        case 429: throw LookupError.rateLimited
        case 403 where response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
                    || response.value(forHTTPHeaderField: "Retry-After") != nil:
            throw LookupError.rateLimited
        default: throw LookupError.unavailable
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let release = try? decoder.decode(Release.self, from: data),
              !release.draft, !release.prerelease else { throw LookupError.unavailable }
        let prefix = "/\(repository.slug.lowercased())/releases/download/"
        let assets = release.assets.filter { asset in
            let url = asset.browser_download_url
            return asset.state == "uploaded"
                && asset.name.lowercased().hasSuffix(".ipa")
                && url.scheme?.lowercased() == "https"
                && url.host?.lowercased() == "github.com"
                && url.user == nil && url.password == nil && url.port == nil
                && url.query == nil && url.fragment == nil
                && url.path.lowercased().hasPrefix(prefix)
                && url.lastPathComponent == asset.name
        }
        guard !assets.isEmpty else { throw LookupError.noIPA }
        return Release(tag_name: release.tag_name, draft: false, prerelease: false, assets: assets, published_at: release.published_at)
    }
}

enum GitHubTokenStore {
    static let createURL = URL(string: "https://github.com/settings/personal-access-tokens/new")!

    enum StorageError: Error { case invalid, keychain }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.kdt.livecontainer.github-api",
         kSecAttrAccount as String: "fine-grained-token"]
    }

    static func normalized(_ value: String) -> String? {
        let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("github_pat_"), (24...512).contains(token.utf8.count),
              token.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
              }) else { return nil }
        return token
    }

    static func read() -> String? {
        var item = query
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8).flatMap(normalized)
    }

    static func save(_ input: String) throws {
        guard let token = normalized(input) else { throw StorageError.invalid }
        let value = Data(token.utf8)
        var item = query
        item[kSecValueData as String] = value
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let changes = [kSecValueData as String: value]
            guard SecItemUpdate(query as CFDictionary, changes as CFDictionary) == errSecSuccess else {
                throw StorageError.keychain
            }
        } else if status != errSecSuccess {
            throw StorageError.keychain
        }
    }

    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError.keychain }
    }
}

enum GitHubAPI {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    static func isAPI(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme?.lowercased() == "https" && url.host?.lowercased() == "api.github.com"
            && url.port == nil && url.user == nil && url.password == nil
    }

    static func authorized(_ request: URLRequest, token: String?) -> URLRequest {
        var request = request
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        if isAPI(request.url), let token = token.flatMap(GitHubTokenStore.normalized) {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    static func data(for request: URLRequest, session: URLSession) async throws -> (Data, URLResponse) {
        guard isAPI(request.url) else { throw GitHubReleaseImport.LookupError.unavailable }
        let secured = authorized(request, token: GitHubTokenStore.read())
        return try await session.data(for: secured, delegate: APIRedirectGuard())
    }

    final class APIRedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(GitHubAPI.isAPI(request.url) ? request : nil)
        }
    }
}
