import Foundation
import XCTest
import Hosting
@testable import Avatars

final class AvatarServiceTests: XCTestCase {
    func testServiceFromRemoteURLForms() {
        XCTAssertEqual(AvatarService(remoteURL: "https://github.com/apple/swift-argument-parser.git"), .gitHub(repository: HostedRepository(host: .gitHub, owner: "apple", name: "swift-argument-parser")))
        XCTAssertEqual(AvatarService(remoteURL: "git@github.com:apple/swift.git"), .gitHub(repository: HostedRepository(host: .gitHub, owner: "apple", name: "swift")))
        XCTAssertEqual(AvatarService(remoteURL: "ssh://git@ssh.github.com:443/Owner/Repo/"), .gitHub(repository: HostedRepository(host: .gitHub, owner: "Owner", name: "Repo")))
        XCTAssertEqual(AvatarService(remoteURL: "https://user@GitHub.com/o"), .gitHub(repository: nil))
        XCTAssertEqual(AvatarService(remoteURL: "git@gitlab.com:group/sub/project.git"), .gitLab(base: URL(string: "https://gitlab.com")!))
        XCTAssertEqual(AvatarService(remoteURL: "https://gitlab.example.org/team/app"), .gitLab(base: URL(string: "https://gitlab.example.org")!))
        XCTAssertEqual(AvatarService(remoteURL: "git@bitbucket.org:team/app.git"), .none)
        XCTAssertEqual(AvatarService(remoteURL: "https://git.example.com/team/app"), .none)
        XCTAssertEqual(AvatarService(remoteURL: "/Users/me/repos/app.git"), .none)
        XCTAssertEqual(AvatarService(remoteURL: "../app"), .none)
        XCTAssertEqual(AvatarService(remoteURL: "file:///Users/me/app"), .none)
    }

    func testRemotePreferenceUpstreamThenOriginThenFirst() {
        let remotes = [(name: "fork", url: "a"), (name: "origin", url: "b"), (name: "upstream", url: "c")]
        XCTAssertEqual(AvatarService.remoteURL(in: remotes, upstreamRemote: "upstream"), "c")
        XCTAssertEqual(AvatarService.remoteURL(in: remotes, upstreamRemote: nil), "b")
        XCTAssertEqual(AvatarService.remoteURL(in: remotes, upstreamRemote: "gone"), "b")
        XCTAssertEqual(AvatarService.remoteURL(in: [(name: "fork", url: "a"), (name: "z", url: "z")], upstreamRemote: nil), "a")
        XCTAssertNil(AvatarService.remoteURL(in: [], upstreamRemote: nil))
    }
}

final class AvatarPlanTests: XCTestCase {
    func testNoreplyAddresses() {
        func pictures(_ email: String) -> [AvatarStep.Kind] {
            AvatarPlan.steps(email: email, commit: String(repeating: "a", count: 40), service: .gitHub(repository: nil), sources: .remoteHost, pixels: 56).map(\.kind)
        }
        XCTAssertEqual(pictures("12345+Octo-Cat@users.noreply.github.com"), [.image(URL(string: "https://avatars.githubusercontent.com/u/12345?s=56&v=4")!)])
        XCTAssertEqual(pictures("49699333+dependabot[bot]@users.noreply.github.com"), [.image(URL(string: "https://avatars.githubusercontent.com/u/49699333?s=56&v=4")!)])
        XCTAssertEqual(pictures("OctoCat@users.noreply.github.com"), [.image(URL(string: "https://github.com/octocat.png?size=56")!)])
        for other in ["dependabot[bot]@users.noreply.github.com", "abc+octocat@users.noreply.github.com", "octocat@github.com", "a/b@users.noreply.github.com"] {
            XCTAssertEqual(pictures(other), [], other)
        }
    }

    func testOwnerPictureLoadsThroughTheProfileRedirect() {
        // The by-login address on avatars.githubusercontent.com answers organisations such as troii with the default octocat.
        let step = AvatarPlan.ownerStep(login: "Troii", on: .gitHub, pixels: 64)
        XCTAssertEqual(step?.kind, .image(URL(string: "https://github.com/Troii.png?size=64")!))
        XCTAssertEqual(step?.cacheKey, "github-owner|troii|64")
        XCTAssertNil(AvatarPlan.ownerStep(login: "a/b", on: .gitHub, pixels: 64))
    }

    func testStepsPerServiceAndSources() {
        let sha = String(repeating: "a", count: 40)
        let noreply = AvatarPlan.steps(email: "1+me@users.noreply.github.com", commit: sha, service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: "r")), sources: .remoteHost, pixels: 56)
        XCTAssertEqual(noreply.map(\.kind), [.image(URL(string: "https://avatars.githubusercontent.com/u/1?s=56&v=4")!)])

        let other = AvatarPlan.steps(email: " Me@Example.com ", commit: sha, service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: "r")), sources: .remoteHost, pixels: 56)
        XCTAssertEqual(other.map(\.kind), [.gitHubCommits(repository: HostedRepository(host: .gitHub, owner: "o", name: "r"), commit: sha, email: "me@example.com", pixels: 56)])
        XCTAssertEqual(other.first?.cacheKey, "github|me@example.com|56")

        let withGravatar = AvatarPlan.steps(email: "me@example.com", commit: sha, service: .gitHub(repository: nil), sources: .remoteHostAndGravatar, pixels: 56)
        // SHA-256 of "me@example.com".
        XCTAssertEqual(withGravatar.map(\.kind), [.image(URL(string: "https://gravatar.com/avatar/8c2a47d3bdb8d3096a6479f53eac3b724291db5f1c31611100f675be5537329d?s=56&d=404")!)])

        let gitLab = AvatarPlan.steps(email: "me@example.com", commit: sha, service: .gitLab(base: URL(string: "https://gitlab.com")!), sources: .remoteHost, pixels: 48)
        XCTAssertEqual(gitLab.map(\.kind), [.gitLabLookup(URL(string: "https://gitlab.com/api/v4/avatar?email=me@example.com&size=48")!)])

        XCTAssertTrue(AvatarPlan.steps(email: "me@example.com", commit: sha, service: .none, sources: .remoteHost, pixels: 56).isEmpty)
        XCTAssertTrue(AvatarPlan.steps(email: "not an address", commit: sha, service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: "r")), sources: .remoteHostAndGravatar, pixels: 56).isEmpty)
    }
}

final class AvatarDiskCacheTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("avatar-cache-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testPicturesAndMissesExpireSeparately() {
        let cache = AvatarDiskCache(directory: directory, imageLifetime: 7 * 86_400, missingLifetime: 3 * 86_400)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        cache.write(.image(Data([1, 2, 3])), for: "found", now: start)
        cache.write(.missing, for: "none", now: start)
        XCTAssertEqual(cache.read("found", now: start.addingTimeInterval(6 * 86_400)), .image(Data([1, 2, 3])))
        XCTAssertEqual(cache.read("none", now: start.addingTimeInterval(2 * 86_400)), .missing)
        XCTAssertNil(cache.read("none", now: start.addingTimeInterval(4 * 86_400)))
        XCTAssertNil(cache.read("found", now: start.addingTimeInterval(8 * 86_400)))
        // Expired entries are gone, not only skipped.
        XCTAssertNil(cache.read("found", now: start))
    }

    func testANewOutcomeReplacesTheOther() {
        let cache = AvatarDiskCache(directory: directory)
        let now = Date()
        cache.write(.missing, for: "key", now: now)
        cache.write(.image(Data([9])), for: "key", now: now)
        XCTAssertEqual(cache.read("key", now: now), .image(Data([9])))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 1)
    }
}

final class AvatarCacheCleanupTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("avatar-cleanup-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func names() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
    }

    /// Entries never read again still leave once expired, and the folder stays under its limit by dropping the oldest.
    func testSweepRemovesExpiredThenOldestBeyondTheLimit() throws {
        let cache = AvatarDiskCache(directory: directory, imageLifetime: 7 * 86_400, missingLifetime: 3 * 86_400, maxBytes: 250)
        let day: TimeInterval = 86_400
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        cache.write(.image(Data(count: 100)), for: "expired picture", now: now.addingTimeInterval(-8 * day))
        cache.write(.missing, for: "expired miss", now: now.addingTimeInterval(-4 * day))
        cache.write(.missing, for: "recent miss", now: now.addingTimeInterval(-1 * day))
        cache.write(.image(Data(count: 100)), for: "oldest", now: now.addingTimeInterval(-6 * day))
        cache.write(.image(Data(count: 100)), for: "middle", now: now.addingTimeInterval(-5 * day))
        cache.write(.image(Data(count: 100)), for: "newest", now: now.addingTimeInterval(-2 * day))
        let unrelated = directory.appendingPathComponent("notes.txt")
        try Data("keep".utf8).write(to: unrelated)
        XCTAssertEqual(try names().count, 7)

        cache.sweep(now: now)

        XCTAssertNil(cache.read("oldest", now: now))
        XCTAssertEqual(cache.read("middle", now: now), .image(Data(count: 100)))
        XCTAssertEqual(cache.read("newest", now: now), .image(Data(count: 100)))
        XCTAssertEqual(cache.read("recent miss", now: now), .missing)
        XCTAssertEqual(try names().count, 4, "expired picture, expired miss and the oldest picture are gone; notes.txt stays")
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    }

    /// Turning avatars off deletes the folder, and a lookup that was still running does not write it back.
    func testDiscardAllDeletesTheCacheAndRunningLookupsDoNotRefillIt() async throws {
        let cache = AvatarDiskCache(directory: directory)
        cache.write(.image(Data([1])), for: "earlier", now: Date())
        let gate = Gate()
        let fetcher = FakeFetcher(gate: gate) { _ in (200, Data([2]), [:]) }
        let resolver = AvatarResolver(cache: cache, fetcher: fetcher)
        let steps = AvatarPlan.steps(email: "1+me@users.noreply.github.com", commit: "c", service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: "r")), sources: .remoteHost, pixels: 56)
        let lookup = Task { await resolver.image(for: steps) }
        // Discard while the request is out.
        await gate.arrived(1)
        await resolver.discardAll()
        await gate.open()
        let image = await lookup.value
        XCTAssertEqual(image, Data([2]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    /// A commit listing that was out when avatars were turned off must not bring back the accounts it names; the next lookup lists again.
    func testDiscardAllKeepsARunningListingFromRecordingAccounts() async throws {
        let listing = #"[{"commit":{"author":{"email":"me@example.com"},"committer":{"email":"you@example.com"}},"author":{"id":42},"committer":{"id":7}}]"#
        let gate = Gate()
        let fetcher = FakeFetcher(gate: gate) { url in url.host == "api.github.com" ? (200, Data(listing.utf8), [:]) : (200, Data(url.path.utf8), [:]) }
        let resolver = AvatarResolver(cache: nil, fetcher: fetcher)
        let steps: @Sendable (String) -> [AvatarStep] = { email in AvatarPlan.steps(email: email, commit: "c", service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: "r")), sources: .remoteHost, pixels: 56) }
        let first = Task { await resolver.image(for: steps("me@example.com")) }
        await gate.arrived(1)
        await resolver.discardAll()
        await gate.open()
        _ = await first.value

        let second = await resolver.image(for: steps("you@example.com"))
        XCTAssertEqual(second, Data("/u/7".utf8))
        XCTAssertEqual(fetcher.urls.filter { $0.host == "api.github.com" }.count, 2)
    }

    func testMemoryCacheDropsTheLeastRecentlyUsed() {
        var cache = AvatarMemoryCache<Int>(capacity: 2)
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        XCTAssertEqual(cache.value(for: "a"), 1)
        cache.insert(3, for: "c")
        XCTAssertEqual(cache.count, 2)
        XCTAssertNil(cache.value(for: "b"))
        XCTAssertEqual(cache.value(for: "a"), 1)
        XCTAssertEqual(cache.value(for: "c"), 3)
    }
}

final class AvatarResolverTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("avatar-resolver-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let sha = String(repeating: "b", count: 40)

    func testConcurrentRequestsForOneAuthorMakeOneRequest() async {
        let fetcher = FakeFetcher { _ in (200, Data([7]), [:]) }
        let resolver = AvatarResolver(cache: AvatarDiskCache(directory: directory), fetcher: fetcher)
        let steps = AvatarPlan.steps(email: "1+me@users.noreply.github.com", commit: sha, service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: "r")), sources: .remoteHost, pixels: 56)
        let results = await withTaskGroup(of: Data?.self) { group in
            for _ in 0..<8 { group.addTask { await resolver.image(for: steps) } }
            return await group.reduce(into: [Data?]()) { $0.append($1) }
        }
        XCTAssertEqual(results, Array(repeating: Data([7]), count: 8))
        XCTAssertEqual(fetcher.urls.count, 1)
    }

    /// One commit list names the accounts of every author on it; addresses without account are remembered as missing, on disk too.
    func testOneCommitListAnswersSeveralAuthors() async {
        let listing = #"[{"sha":"b","commit":{"author":{"email":"Me@Example.com"},"committer":{"email":"noreply@github.com"}},"author":{"id":42},"committer":{"id":19864447}},{"sha":"c","commit":{"author":{"email":"you@example.com"},"committer":{"email":"you@example.com"}},"author":{"id":7},"committer":{"id":7}},{"sha":"d","commit":{"author":{"email":"nobody@example.com"},"committer":{"email":"you@example.com"}},"author":null,"committer":{"id":7}}]"#
        let fetcher = FakeFetcher { url in
            if url.host == "api.github.com" { return (200, Data(listing.utf8), [:]) }
            return (200, Data(url.path.utf8), [:])
        }
        let cache = AvatarDiskCache(directory: directory)
        let resolver = AvatarResolver(cache: cache, fetcher: fetcher)
        let sha = sha
        let steps: @Sendable (String) -> [AvatarStep] = { email in
            AvatarPlan.steps(email: email, commit: sha, service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: "r")), sources: .remoteHost, pixels: 56)
        }
        let results = await withTaskGroup(of: (String, Data?).self) { group in
            for email in ["me@example.com", "you@example.com", "nobody@example.com"] { group.addTask { (email, await resolver.image(for: steps(email))) } }
            return await group.reduce(into: [String: Data?]()) { $0[$1.0] = $1.1 }
        }
        XCTAssertEqual(results["me@example.com"], Data("/u/42".utf8))
        XCTAssertEqual(results["you@example.com"], Data("/u/7".utf8))
        XCTAssertEqual(results["nobody@example.com"], .some(nil))
        XCTAssertEqual(fetcher.urls.filter { $0.host == "api.github.com" }.map(\.absoluteString), ["https://api.github.com/repos/o/r/commits?sha=\(sha)&per_page=100"])
        XCTAssertEqual(fetcher.urls.count, 3)

        // A later run answers all three from disk without the network.
        let offline = FakeFetcher { _ in throw URLError(.notConnectedToInternet) }
        let later = AvatarResolver(cache: cache, fetcher: offline)
        let again = await later.image(for: steps("me@example.com"))
        let stillNone = await later.image(for: steps("nobody@example.com"))
        XCTAssertEqual(again, Data("/u/42".utf8))
        XCTAssertNil(stillNone)
        XCTAssertTrue(offline.urls.isEmpty)
    }

    /// A private repository answers only with a signed-in account's token. Signed out its author is a miss; after a sign-in and `forgetMisses` the same lookup finds the picture, and the token went only to the API.
    func testSignedInAccountFindsAuthorsOfAPrivateRepository() async {
        let listing = #"[{"commit":{"author":{"email":"me@example.com"},"committer":{"email":"me@example.com"}},"author":{"id":42},"committer":{"id":42}}]"#
        let fetcher = FakeFetcher { _ in (404, Data(), [:]) }
        let signedIn = FakeFetcher { url in
            if url.host == "api.github.com" { return (200, Data(listing.utf8), [:]) }
            return (200, Data(url.path.utf8), [:])
        }
        let token = TokenBox()
        let current = Switch(signedOut: fetcher, signedIn: signedIn, token: token)
        let resolver = AvatarResolver(cache: AvatarDiskCache(directory: directory), fetcher: current, authorization: OneRepositoryAuthorization(repository: HostedRepository(host: .gitHub, owner: "o", name: "private"), token: token))
        let steps = AvatarPlan.steps(email: "me@example.com", commit: sha, service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: "private")), sources: .remoteHost, pixels: 56)
        let signedOutResult = await resolver.image(for: steps)
        XCTAssertNil(signedOutResult)

        await token.set("t")
        await resolver.forgetMisses()
        let found = await resolver.image(for: steps)
        XCTAssertEqual(found, Data("/u/42".utf8))
        XCTAssertEqual(signedIn.authorizedURLs.map(\.host), ["api.github.com"])
        XCTAssertEqual(signedIn.urls.count, 2)
    }

    /// Authors waiting on another author's listing resume once it finished, instead of finding the finished listing over and over;
    /// an author missing from it, such as one on a side branch, then lists from their own commit.
    func testManyAuthorsWaitingOnOneListingAllResolve() async {
        let emails = (0..<20).map { "author\($0)@example.com" }
        let listing = "[" + emails.enumerated().map { #"{"commit":{"author":{"email":"\#($1)"},"committer":{"email":"\#($1)"}},"author":{"id":\#($0 + 1)},"committer":{"id":\#($0 + 1)}}"# }.joined(separator: ",") + "]"
        let fetcher = FakeFetcher { url in url.host == "api.github.com" ? (200, Data(listing.utf8), [:]) : (200, Data(url.path.utf8), [:]) }
        let resolver = AvatarResolver(cache: nil, fetcher: fetcher)
        let sha = sha
        let found = await withTaskGroup(of: Int.self) { group in
            for email in emails + ["side@example.com"] {
                group.addTask { await resolver.image(for: AvatarPlan.steps(email: email, commit: sha, service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: "r")), sources: .remoteHost, pixels: 56)) == nil ? 0 : 1 }
            }
            return await group.reduce(0, +)
        }
        XCTAssertEqual(found, emails.count)
        XCTAssertEqual(fetcher.urls.filter { $0.host == "api.github.com" }.count, 2)
    }

    /// An unpushed commit costs one listing and one look at the repository; a private repository stops all further listings.
    func testUnknownCommitsAndPrivateRepositories() async {
        let fetcher = FakeFetcher { _ in (404, Data(), [:]) }
        let resolver = AvatarResolver(cache: AvatarDiskCache(directory: directory), fetcher: fetcher)
        for (email, commit) in [("a@example.com", "c1"), ("b@example.com", "c1"), ("c@example.com", "c2")] {
            let image = await resolver.image(for: AvatarPlan.steps(email: email, commit: commit, service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: "private")), sources: .remoteHost, pixels: 56))
            XCTAssertNil(image)
        }
        XCTAssertEqual(fetcher.urls.map(\.path), ["/repos/o/private/commits", "/repos/o/private"])
        // Not stored as missing: signed-out GitHub only could not say.
        XCTAssertNil(AvatarDiskCache(directory: directory).read("github|a@example.com|56", now: Date()))
    }

    func testCommitMissingFromOnePublicRepositoryCanResolveInAnother() async {
        let listing = #"[{"commit":{"author":{"email":"me@example.com"}},"author":{"id":42}}]"#
        let fetcher = FakeFetcher { url in
            switch url.path {
            case "/repos/o/first/commits": return (422, Data(), [:])
            case "/repos/o/second/commits": return (200, Data(listing.utf8), [:])
            default: return (200, Data(url.path.utf8), [:])
            }
        }
        let resolver = AvatarResolver(cache: nil, fetcher: fetcher)
        let first = AvatarPlan.steps(email: "me@example.com", commit: sha, service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: "first")), sources: .remoteHost, pixels: 56)
        let second = AvatarPlan.steps(email: "me@example.com", commit: sha, service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: "second")), sources: .remoteHost, pixels: 56)
        let missing = await resolver.image(for: first)
        let stillMissing = await resolver.image(for: first)
        let found = await resolver.image(for: second)
        XCTAssertNil(missing)
        XCTAssertNil(stillMissing)
        XCTAssertEqual(found, Data("/u/42".utf8))
        XCTAssertEqual(fetcher.urls.map(\.path), ["/repos/o/first/commits", "/repos/o/first", "/repos/o/second/commits", "/u/42"])
    }

    func testOfflineIsNotRememberedAsMissing() async {
        let cache = AvatarDiskCache(directory: directory)
        let steps = AvatarPlan.steps(email: "me@example.com", commit: sha, service: .none, sources: .remoteHostAndGravatar, pixels: 56)
        let offline = AvatarResolver(cache: cache, fetcher: FakeFetcher { _ in throw URLError(.notConnectedToInternet) })
        let none = await offline.image(for: steps)
        XCTAssertNil(none)
        let online = AvatarResolver(cache: cache, fetcher: FakeFetcher { _ in (200, Data([5]), [:]) })
        let found = await online.image(for: steps)
        XCTAssertEqual(found, Data([5]))
    }

    func testRateLimitStopsGitHubLookupsButNotGravatar() async {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fetcher = FakeFetcher { url in
            if url.host == "api.github.com" { return (403, Data(), ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "\(Int(now.timeIntervalSince1970) + 600)"]) }
            return (404, Data(), [:])
        }
        let resolver = AvatarResolver(cache: AvatarDiskCache(directory: directory), fetcher: fetcher, now: { now })
        for email in ["a@example.com", "b@example.com", "c@example.com"] {
            _ = await resolver.image(for: AvatarPlan.steps(email: email, commit: sha, service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: "r")), sources: .remoteHostAndGravatar, pixels: 56))
        }
        XCTAssertEqual(fetcher.urls.filter { $0.host == "api.github.com" }.count, 1)
        XCTAssertEqual(fetcher.urls.filter { $0.host == "gravatar.com" }.count, 3)
        // Rate-limited lookups were not stored as misses.
        XCTAssertNil(AvatarDiskCache(directory: directory).read("github|b@example.com|56", now: now))
    }

    func testGitLabGravatarFallbackCountsAsNone() async {
        let fetcher = FakeFetcher { url in
            if url.path.hasSuffix("/api/v4/avatar") { return (200, Data(#"{"avatar_url":"https://secure.gravatar.com/avatar/abc?s=56&d=identicon"}"#.utf8), [:]) }
            return (200, Data([3]), [:])
        }
        let resolver = AvatarResolver(cache: nil, fetcher: fetcher)
        let image = await resolver.image(for: AvatarPlan.steps(email: "me@example.com", commit: sha, service: .gitLab(base: URL(string: "https://gitlab.com")!), sources: .remoteHost, pixels: 56))
        XCTAssertNil(image)
        XCTAssertEqual(fetcher.urls.count, 1)

        let ownPicture = "https://gitlab.com/uploads/-/system/user/avatar/1/a.png"
        let hosting = FakeFetcher { url in
            if url.path.hasSuffix("/api/v4/avatar") { return (200, Data(#"{"avatar_url":"\#(ownPicture)"}"#.utf8), [:]) }
            return (200, Data([3]), [:])
        }
        _ = await AvatarResolver(cache: nil, fetcher: hosting).image(for: AvatarPlan.steps(email: "me@example.com", commit: sha, service: .gitLab(base: URL(string: "https://gitlab.com")!), sources: .remoteHost, pixels: 56))
        XCTAssertEqual(hosting.urls.last?.absoluteString, ownPicture)
    }
}

/// What GitHub said survives a launch: accounts, absences, private repositories and the rate limit, each until its lifetime ends.
final class GitHubLookupMemoryTests: XCTestCase {
    private var directory: URL!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("avatar-state-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func steps(_ email: String, repository name: String = "r") -> [AvatarStep] {
        AvatarPlan.steps(email: email, commit: "c", service: .gitHub(repository: HostedRepository(host: .gitHub, owner: "o", name: name)), sources: .remoteHost, pixels: 56)
    }

    private func resolver(_ fetcher: FakeFetcher, at date: Date) -> AvatarResolver {
        AvatarResolver(cache: AvatarDiskCache(directory: directory), fetcher: fetcher, now: { date })
    }

    /// Addresses named by an earlier run's listing need no listing after a launch, also those without account; once their lifetime ended they are listed again.
    func testAccountsAndAbsencesFromAListingSurviveALaunch() async {
        let listing = #"[{"commit":{"author":{"email":"me@example.com"},"committer":{"email":"ghost@example.com"}},"author":{"id":42},"committer":null}]"#
        let online = FakeFetcher { url in url.host == "api.github.com" ? (200, Data(listing.utf8), [:]) : (200, Data(url.path.utf8), [:]) }
        // Only the listing ran in the first launch: "me" was never drawn, so no picture is cached for it.
        _ = await resolver(online, at: start).image(for: steps("someone@example.com"))
        XCTAssertEqual(online.urls.count, 1)

        let later = FakeFetcher { url in url.host == "api.github.com" ? (500, Data(), [:]) : (200, Data(url.path.utf8), [:]) }
        let relaunched = resolver(later, at: start.addingTimeInterval(day))
        let me = await relaunched.image(for: steps("me@example.com"))
        let ghost = await relaunched.image(for: steps("ghost@example.com"))
        XCTAssertEqual(me, Data("/u/42".utf8))
        XCTAssertNil(ghost)
        XCTAssertEqual(later.urls.map(\.path), ["/u/42"])

        // The absence lasts as long as a miss, the account as long as a picture.
        let afterMisses = FakeFetcher { _ in (500, Data(), [:]) }
        let state = AvatarDiskCache(directory: directory).readGitHubState(now: start.addingTimeInterval(4 * day))
        XCTAssertEqual(state.accounts.values.map(\.id), [42])
        XCTAssertNil(state.accounts[GitHubLookupState.key("ghost@example.com")])
        _ = await resolver(afterMisses, at: start.addingTimeInterval(8 * day)).image(for: steps("other@example.com"))
        XCTAssertEqual(afterMisses.urls.filter { $0.host == "api.github.com" }.count, 1)
        XCTAssertTrue(AvatarDiskCache(directory: directory).readGitHubState(now: start.addingTimeInterval(8 * day)).accounts.isEmpty)
    }

    /// A used-up rate limit is respected by the next launch until its reset time, and then lifted.
    func testRateLimitResetSurvivesALaunch() async {
        let reset = start.addingTimeInterval(1800)
        let limited = FakeFetcher { _ in (403, Data(), ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "\(Int(reset.timeIntervalSince1970))"]) }
        _ = await resolver(limited, at: start).image(for: steps("a@example.com"))
        XCTAssertEqual(limited.urls.count, 1)

        let before = FakeFetcher { _ in (200, Data("[]".utf8), [:]) }
        let none = await resolver(before, at: start.addingTimeInterval(600)).image(for: steps("b@example.com"))
        XCTAssertNil(none)
        XCTAssertTrue(before.urls.isEmpty)

        let after = FakeFetcher { _ in (200, Data("[]".utf8), [:]) }
        _ = await resolver(after, at: reset.addingTimeInterval(1)).image(for: steps("b@example.com"))
        XCTAssertEqual(after.urls.map(\.path), ["/repos/o/r/commits"])
    }

    /// A repository signed-out GitHub does not show is not asked again after a launch until a miss would expire.
    func testPrivateRepositorySurvivesALaunch() async {
        let hidden = FakeFetcher { _ in (404, Data(), [:]) }
        _ = await resolver(hidden, at: start).image(for: steps("a@example.com", repository: "private"))
        XCTAssertEqual(hidden.urls.map(\.path), ["/repos/o/private/commits", "/repos/o/private"])

        let relaunched = FakeFetcher { _ in (404, Data(), [:]) }
        _ = await resolver(relaunched, at: start.addingTimeInterval(day)).image(for: steps("b@example.com", repository: "private"))
        XCTAssertTrue(relaunched.urls.isEmpty)
        // Other repositories are still asked.
        _ = await resolver(relaunched, at: start.addingTimeInterval(day)).image(for: steps("b@example.com", repository: "public"))
        XCTAssertEqual(relaunched.urls.first?.path, "/repos/o/public/commits")

        let expired = FakeFetcher { _ in (404, Data(), [:]) }
        _ = await resolver(expired, at: start.addingTimeInterval(4 * day)).image(for: steps("c@example.com", repository: "private"))
        XCTAssertEqual(expired.urls.first?.path, "/repos/o/private/commits")
    }

    /// A picture found through one repository's host is stored under the address alone, where a repository without host finds it; misses are not.
    func testFoundPicturesAreStoredPerAddress() async {
        let fetcher = FakeFetcher { url in url.path == "/u/1" ? (200, Data([9]), [:]) : (404, Data(), [:]) }
        let resolver = resolver(fetcher, at: start)
        let found = AvatarPlan.personKey(email: "1+me@users.noreply.github.com", sources: .remoteHost, pixels: 56)!
        let none = AvatarPlan.personKey(email: "Nobody@Example.com ", sources: .remoteHost, pixels: 56)!
        XCTAssertEqual(none, "person|remoteHost|nobody@example.com|56")
        _ = await resolver.image(for: steps("1+me@users.noreply.github.com"), personKey: found)
        _ = await resolver.image(for: AvatarPlan.steps(email: "nobody@example.com", commit: "c", service: .none, sources: .remoteHostAndGravatar, pixels: 56), personKey: none)
        let cache = AvatarDiskCache(directory: directory)
        XCTAssertEqual(cache.read(found, now: start), .image(Data([9])))
        XCTAssertNil(cache.read(none, now: start))
    }

    func testFallbackIsStableAndMirrored() {
        let a = AvatarFallback(email: " Me@Example.com", palette: 12)
        XCTAssertEqual(a, AvatarFallback(email: "me@example.com", palette: 12))
        XCTAssertTrue((0..<12).contains(a.tint))
        for row in 0..<5 {
            XCTAssertEqual(Array(a.cells[row * 5..<row * 5 + 5]), Array(a.cells[row * 5..<row * 5 + 5].reversed()))
        }
    }
}

/// Answers from a closure and records every requested URL. With a gate, every request waits until the gate opens.
final class FakeFetcher: AvatarFetching, @unchecked Sendable {
    typealias Answer = (status: Int, data: Data, headers: [String: String])
    private let answer: @Sendable (URL) throws -> Answer
    private let gate: Gate?
    private let lock = NSLock()
    private var requested: [URL] = []
    private var authorized: [URL] = []

    init(gate: Gate? = nil, _ answer: @escaping @Sendable (URL) throws -> Answer) {
        self.gate = gate
        self.answer = answer
    }

    var urls: [URL] { lock.withLock { requested } }
    /// The requests that carried an Authorization header.
    var authorizedURLs: [URL] { lock.withLock { authorized } }

    func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        lock.withLock {
            requested.append(url)
            if request.value(forHTTPHeaderField: "Authorization") != nil { authorized.append(url) }
        }
        // Lets concurrent callers overlap, as real requests would.
        await Task.yield()
        await gate?.pass()
        let (status, data, headers) = try answer(url)
        return (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}

/// Holds requests until `open`, and tells a test when requests arrived, so tests wait on events instead of time.
actor Gate {
    private var isOpen = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var arrivals = 0
    private var arrivalWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func pass() async {
        arrivals += 1
        let reached = arrivalWaiters.filter { $0.count <= arrivals }
        arrivalWaiters.removeAll { $0.count <= arrivals }
        reached.forEach { $0.continuation.resume() }
        guard !isOpen else { return }
        await withCheckedContinuation { held.append($0) }
    }

    func open() {
        isOpen = true
        held.forEach { $0.resume() }
        held = []
    }

    func arrived(_ count: Int) async {
        guard arrivals < count else { return }
        await withCheckedContinuation { arrivalWaiters.append((count, $0)) }
    }
}

final class AvatarModeTests: XCTestCase {
    func testStoredChoiceAndTheEarlierKeys() {
        XCTAssertNil(AvatarMode.stored(nil, legacyEnabled: nil, legacySources: nil))
        XCTAssertEqual(AvatarMode.stored(nil, legacyEnabled: false, legacySources: "remoteHostAndGravatar"), .initialsOnly)
        XCTAssertEqual(AvatarMode.stored(nil, legacyEnabled: true, legacySources: nil), .remoteHost)
        XCTAssertEqual(AvatarMode.stored(nil, legacyEnabled: true, legacySources: "remoteHostAndGravatar"), .remoteHostAndGravatar)
        XCTAssertEqual(AvatarMode.stored("pictures", legacyEnabled: nil, legacySources: "remoteHost"), .remoteHost)
        XCTAssertEqual(AvatarMode.stored("pictures", legacyEnabled: false, legacySources: "remoteHostAndGravatar"), .remoteHostAndGravatar)
        XCTAssertEqual(AvatarMode.stored("remoteHostAndGravatar", legacyEnabled: false, legacySources: "remoteHost"), .remoteHostAndGravatar)
        XCTAssertEqual(AvatarMode.stored("initialsOnly", legacyEnabled: true, legacySources: nil), .initialsOnly)
        XCTAssertEqual(AvatarMode.stored("unknown", legacyEnabled: true, legacySources: nil), .initialsOnly)
    }
}

actor TokenBox {
    private(set) var value: String?
    func set(_ token: String) { value = token }
}

/// Answers through `signedIn` once the token is set, like a repository that shows itself only to its members.
struct Switch: AvatarFetching {
    let signedOut: FakeFetcher
    let signedIn: FakeFetcher
    let token: TokenBox

    func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await (await token.value == nil ? signedOut : signedIn).fetch(request)
    }
}

/// Signs requests for one repository once its token is set, as `HostingAccounts` does for the account that fits it.
struct OneRepositoryAuthorization: HostingAuthorization {
    let repository: HostedRepository
    let token: TokenBox

    func authorized(_ request: URLRequest, for repository: HostedRepository) async -> URLRequest? {
        guard repository == self.repository, let value = await token.value else { return nil }
        var signed = request
        signed.setValue("bearer \(value)", forHTTPHeaderField: "Authorization")
        return signed
    }
}
