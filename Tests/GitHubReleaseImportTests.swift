import Foundation

@main
struct GitHubReleaseImportTests {
    static func main() async throws {
        typealias Lookup = GitHubReleaseImport
        let repo = try Lookup.Repository(" https://github.com/Example/Project.git/\n")
        precondition(repo.slug == "Example/Project")
        precondition(repo.request.url?.absoluteString == "https://api.github.com/repos/Example/Project/releases/latest")
        let releasesPage = try Lookup.Repository("https://github.com/Example/Project/releases")
        precondition(releasesPage.slug == repo.slug)

        for invalid in ["http://github.com/Example/Project", "https://github.com.evil.com/Example/Project",
                        "https://github.com@evil.com/Example/Project", "https://x@github.com/Example/Project",
                        "https://github.com:443/Example/Project", "https://github.com/Example//Project",
                        "https://github.com/Example/%2e%2e", "https://github.com/Example/Project/tree/main",
                        "https://github.com/Example/Project?foo=bar", "https://github.com/Example/Project#readme"] {
            do {
                _ = try Lookup.Repository(invalid)
                fatalError("Accepted invalid URL: \(invalid)")
            } catch Lookup.LookupError.invalidRepository {}
        }

        func asset(_ name: String, slug: String = repo.slug, host: String = "github.com", state: String = "uploaded") -> [String: String] {
            ["name": name, "browser_download_url": "https://\(host)/\(slug)/releases/download/v1/\(name)", "state": state]
        }

        func response(_ status: Int = 200, _ headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(url: repo.request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        }

        func release(_ assets: [[String: String]], draft: Bool = false, prerelease: Bool = false) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "tag_name": "v1", "draft": draft, "prerelease": prerelease, "assets": assets
            ])
        }

        func expectError(_ expected: Lookup.LookupError, _ data: Data, _ http: HTTPURLResponse) throws {
            do {
                _ = try Lookup.decode(data, response: http, repository: repo)
                fatalError("Expected \(expected)")
            } catch let error as Lookup.LookupError {
                precondition(error == expected, "Got \(error), expected \(expected)")
            }
        }

        let data = try release([asset("Base.ipa"), asset("Combined+Extra.IPA"), asset("notes.zip"),
                                asset("WrongRepo.ipa", slug: "Other/Project"),
                                asset("WrongHost.ipa", host: "example.org"), asset("Incomplete.ipa", state: "new")])
        let result = try Lookup.decode(data, response: response(), repository: repo)
        precondition(result.tag_name == "v1")
        precondition(result.assets.map(\.name) == ["Base.ipa", "Combined+Extra.IPA"])

        try expectError(.noIPA, release([asset("app.apk")]), response())
        try expectError(.unavailable, release([asset("Base.ipa")], draft: true), response())
        try expectError(.unavailable, release([asset("Base.ipa")], prerelease: true), response())
        try expectError(.unavailable, Data("<html>".utf8), response())
        try expectError(.notFound, Data(), response(404))
        try expectError(.rateLimited, Data(), response(403, ["X-RateLimit-Remaining": "0"]))
        try expectError(.rateLimited, Data(), response(429))
        try expectError(.unavailable, Data(), response(503))
        print("PASS: repository parsing, release filtering, and eight error cases")

        if CommandLine.arguments.contains("--live") {
            let repository = try Lookup.Repository("https://github.com/LiveContainer/LiveContainer")
            let live = try await Lookup.load(repository)
            precondition(live.assets.count > 1)
            print("PASS: live release \(live.tag_name) yielded \(live.assets.map(\.name))")
            let selected = live.assets[0]
            let (file, response) = try await URLSession.shared.download(from: selected.browser_download_url)
            defer { try? FileManager.default.removeItem(at: file) }
            precondition((response as? HTTPURLResponse)?.statusCode == 200)
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let header = try handle.read(upToCount: 4)
            precondition(header == Data([0x50, 0x4b, 0x03, 0x04]))
            print("PASS: selected \(selected.name) downloads as an IPA archive")
        }
    }
}
