import Foundation

enum GitReleaseImport {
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

    struct Release: Decodable, Hashable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
        let published_at: Date?
    }
}
