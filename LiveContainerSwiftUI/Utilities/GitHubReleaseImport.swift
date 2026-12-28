import Foundation

enum GitHubReleaseImport {
    enum LookupError: Error {
        case invalidRepository, notFound, rateLimited, unavailable, noIPA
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

        var request: URLRequest {
            // Both path components are validated before this URL is constructed.
            let url = URL(string: "https://api.github.com/repos/\(slug)/releases/latest")!
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            return request
        }
    }

    struct Asset: Decodable {
        let name: String
        let state: String
        let browser_download_url: URL
    }

    struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    static func load(_ repository: Repository, session: URLSession = .shared) async throws -> Release {
        let (data, response) = try await session.data(for: repository.request)
        guard let http = response as? HTTPURLResponse else { throw LookupError.unavailable }
        return try decode(data, response: http, repository: repository)
    }

    static func decode(_ data: Data, response: HTTPURLResponse, repository: Repository) throws -> Release {
        switch response.statusCode {
        case 200: break
        case 404: throw LookupError.notFound
        case 429: throw LookupError.rateLimited
        case 403 where response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
                    || response.value(forHTTPHeaderField: "Retry-After") != nil:
            throw LookupError.rateLimited
        default: throw LookupError.unavailable
        }
        guard let release = try? JSONDecoder().decode(Release.self, from: data),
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
        return Release(tag_name: release.tag_name, draft: false, prerelease: false, assets: assets)
    }
}
