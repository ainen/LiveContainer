import Foundation
import Security
import CryptoKit

enum GitHubReleaseImport {
    enum LookupError: Error {
        case invalidRepository, notFound, rateLimited, unauthorized, unavailable, noIPA
    }

    enum Provider: String {
        case github = "github.com"
        case gitlab = "gitlab.com"

        var name: String { self == .github ? "GitHub" : "GitLab" }
        var tokenPrefix: String { self == .github ? "github_pat_" : "glpat-" }
        var createTokenURL: URL {
            switch self {
            case .github: URL(string: "https://github.com/settings/personal-access-tokens/new")!
            case .gitlab: URL(string: "https://gitlab.com/-/user_settings/personal_access_tokens")!
            }
        }
    }

    struct Repository {
        let provider: Provider
        let owner: String
        let name: String

        init(_ input: String) throws {
            guard let parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
                  parts.scheme?.lowercased() == "https", let host = parts.host?.lowercased(),
                  let provider = Provider(rawValue: host),
                  parts.user == nil, parts.password == nil, parts.port == nil,
                  parts.query == nil, parts.fragment == nil else {
                throw LookupError.invalidRepository
            }
            var path = Array(parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false))
            if path.last == "" { path.removeLast() }
            guard path.count >= 3, path.removeFirst().isEmpty else { throw LookupError.invalidRepository }
            if provider == .github, path.count == 3, path.last == "releases" { path.removeLast() }
            if provider == .gitlab, path.suffix(2) == ["-", "releases"] { path.removeLast(2) }
            guard (2...12).contains(path.count),
                  provider != .github || path.count == 2 else { throw LookupError.invalidRepository }
            var name = String(path.removeLast())
            if name.hasSuffix(".git") { name = String(name.dropLast(4)) }
            let valid = path.allSatisfy {
                $0.range(of: provider == .github ? #"^[A-Za-z0-9][A-Za-z0-9-]*$"# : #"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#,
                         options: .regularExpression) != nil
            }
            guard valid, name.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil,
                  name != ".", name != ".." else { throw LookupError.invalidRepository }
            self.provider = provider
            self.owner = path.joined(separator: "/")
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

        var sourceURL: URL { URL(string: "https://\(provider.rawValue)/\(slug.lowercased())")! }

        var gitLabProjectEndpoint: URL {
            let encodedPath = slug.lowercased().replacingOccurrences(of: "/", with: "%2F")
            return URL(string: "https://gitlab.com/api/v4/projects/\(encodedPath)")!
        }

        var request: URLRequest {
            if provider == .gitlab {
                return URLRequest(url: URL(string: gitLabProjectEndpoint.absoluteString + "/releases/permalink/latest")!,
                                  timeoutInterval: 30)
            }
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
        if repository.provider == .gitlab {
            guard let project = try? await loadGitLabProject(repository, session: session) else {
                return Presentation(repositoryName: nil, summary: nil, icon: nil, publisher: nil)
            }
            let avatar = project.avatar_url.flatMap {
                $0.scheme == "https" && $0.host == "gitlab.com" && $0.user == nil && $0.password == nil && $0.port == nil
                ? $0 : nil
            }
            return Presentation(repositoryName: project.name, summary: sourceSummary(project.description),
                                icon: avatar, publisher: project.namespace?.name ?? repository.owner)
        }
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

    struct GitLabProject: Decodable {
        struct Namespace: Decodable { let name: String }
        let id: Int
        let name: String
        let path_with_namespace: String
        let visibility: String
        let description: String?
        let avatar_url: URL?
        let namespace: Namespace?
    }

    private struct GitLabRelease: Decodable {
        struct Assets: Decodable {
            struct Link: Decodable {
                let url: URL
                let direct_asset_url: URL?
            }
            let links: [Link]
        }
        let tag_name: String
        let released_at: String
        let upcoming_release: Bool?
        let assets: Assets
    }

    static func loadGitLabProject(_ repository: Repository, session: URLSession = GitHubAPI.session) async throws -> GitLabProject {
        guard repository.provider == .gitlab else { throw LookupError.invalidRepository }
        let request = URLRequest(url: repository.gitLabProjectEndpoint, timeoutInterval: 15)
        let (data, response) = try await GitHubAPI.data(for: request, session: session, provider: .gitlab)
        try checkResponse(response)
        guard let project = try? JSONDecoder().decode(GitLabProject.self, from: data),
              project.visibility == "public", project.id > 0,
              project.path_with_namespace.lowercased() == repository.slug.lowercased() else {
            throw LookupError.notFound
        }
        return project
    }

    static func decodeGitLab(_ data: Data, project: GitLabProject) throws -> Release {
        guard project.visibility == "public", project.id > 0,
              let release = try? JSONDecoder().decode(GitLabRelease.self, from: data),
              release.upcoming_release != true else { throw LookupError.notFound }
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let published = clock.date(from: release.released_at) ?? ISO8601DateFormatter().date(from: release.released_at)
        guard let published, published <= Date() else { throw LookupError.notFound }

        let projectPath = "/\(project.path_with_namespace.lowercased())/-/"
        let packagePath = "/api/v4/projects/\(project.id)/packages/generic/"
        var found = Set<String>()
        let assets = release.assets.links.compactMap { link -> Asset? in
            // Check the underlying link as well as the direct-release alias. Neither
            // may take an IPA download to a different project or host.
            let base = link.url
            func safe(_ url: URL) -> Bool {
                guard url.scheme == "https", url.host == "gitlab.com", url.user == nil,
                      url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
                      !url.pathComponents.contains("..") && !url.pathComponents.contains(".") else { return false }
                let path = url.path.lowercased()
                return path.hasPrefix(projectPath + "releases/") || path.hasPrefix(projectPath + "uploads/")
                    || path.hasPrefix(projectPath + "package_files/") || path.hasPrefix(packagePath)
            }
            guard safe(base) else { return nil }
            let url = link.direct_asset_url.flatMap { safe($0) && $0.pathExtension.lowercased() == "ipa" ? $0 : nil } ?? base
            let filename = url.lastPathComponent
            guard url.pathExtension.lowercased() == "ipa", found.insert(filename).inserted else { return nil }
            return Asset(name: filename, state: "uploaded", browser_download_url: url)
        }
        guard !assets.isEmpty else { throw LookupError.noIPA }
        return Release(tag_name: release.tag_name, draft: false, prerelease: false, assets: assets, published_at: published)
    }

    static func load(_ repository: Repository, session: URLSession = GitHubAPI.session) async throws -> Release {
        if repository.provider == .gitlab {
            let project = try await loadGitLabProject(repository, session: session)
            let url = URL(string: "https://gitlab.com/api/v4/projects/\(project.id)/releases/permalink/latest")!
            let (data, response) = try await GitHubAPI.data(for: URLRequest(url: url, timeoutInterval: 30),
                                                            session: session, provider: .gitlab)
            try checkResponse(response)
            return try decodeGitLab(data, project: project)
        }
        let (data, response) = try await GitHubAPI.data(for: repository.request, session: session)
        guard let http = response as? HTTPURLResponse else { throw LookupError.unavailable }
        return try decode(data, response: http, repository: repository)
    }

    static func checkResponse(_ response: URLResponse) throws {
        guard let response = response as? HTTPURLResponse else { throw LookupError.unavailable }
        switch response.statusCode {
        case 200: break
        case 401: throw LookupError.unauthorized
        case 404: throw LookupError.notFound
        case 429: throw LookupError.rateLimited
        case 403 where response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
                    || response.value(forHTTPHeaderField: "RateLimit-Remaining") == "0"
                    || response.value(forHTTPHeaderField: "Retry-After") != nil:
            throw LookupError.rateLimited
        default: throw LookupError.unavailable
        }
    }

    static func decode(_ data: Data, response: HTTPURLResponse, repository: Repository) throws -> Release {
        try checkResponse(response)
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
    typealias Provider = GitHubReleaseImport.Provider

    enum StorageError: Error { case invalid, keychain }

    private static func query(for provider: Provider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: provider == .github ? "com.kdt.livecontainer.github-api" : "com.kdt.livecontainer.gitlab-api",
         kSecAttrAccount as String: provider == .github ? "fine-grained-token" : "read-api-token"]
    }

    static func normalized(_ value: String, provider: Provider = .github) -> String? {
        let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix(provider.tokenPrefix), ((provider == .github ? 24 : 14)...512).contains(token.utf8.count),
              token.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || (provider == .gitlab && $0 == 45)
              }) else { return nil }
        return token
    }

    static func read(provider: Provider = .github) -> String? {
        var item = query(for: provider)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8).flatMap { normalized($0, provider: provider) }
    }

    static func save(_ input: String, provider: Provider = .github) throws {
        guard let token = normalized(input, provider: provider) else { throw StorageError.invalid }
        let value = Data(token.utf8)
        let query = query(for: provider)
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

    static func remove(provider: Provider = .github) throws {
        let status = SecItemDelete(query(for: provider) as CFDictionary)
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

    typealias Provider = GitHubReleaseImport.Provider

    static func isAPI(_ url: URL?, provider: Provider = .github) -> Bool {
        guard let url, url.scheme?.lowercased() == "https",
              url.port == nil, url.user == nil, url.password == nil else { return false }
        switch provider {
        case .github: return url.host?.lowercased() == "api.github.com"
        case .gitlab:
            return url.host?.lowercased() == "gitlab.com" && url.path.hasPrefix("/api/v4/projects/")
        }
    }

    static func authorized(_ request: URLRequest, token: String?, provider: Provider = .github) -> URLRequest {
        var request = request
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        request.setValue(nil, forHTTPHeaderField: "PRIVATE-TOKEN")
        if isAPI(request.url, provider: provider),
           let token = token.flatMap({ GitHubTokenStore.normalized($0, provider: provider) }) {
            switch provider {
            case .github: request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            case .gitlab: request.setValue(token, forHTTPHeaderField: "PRIVATE-TOKEN")
            }
        }
        return request
    }

    static func data(for request: URLRequest, session: URLSession, provider: Provider = .github) async throws -> (Data, URLResponse) {
        guard isAPI(request.url, provider: provider) else { throw GitHubReleaseImport.LookupError.unavailable }
        let secured = authorized(request, token: GitHubTokenStore.read(provider: provider), provider: provider)
        return try await session.data(for: secured, delegate: APIRedirectGuard(provider: provider))
    }

    final class APIRedirectGuard: NSObject, URLSessionTaskDelegate {
        let provider: Provider
        init(provider: Provider) { self.provider = provider }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(GitHubAPI.isAPI(request.url, provider: provider) ? request : nil)
        }
    }
}
