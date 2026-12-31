import AppKit
import Avatars
import GitBonsaiTestSupport
import GitEngine
import Hosting
import System
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

/// Renders the README's main-window screenshots, light and dark, into `docs/screenshots`: `GITBONSAI_README_SCREENSHOTS=1 swift test --filter ReadmeScreenshotTests`.
/// The repository has GitHub remotes and the account's pull request request is answered with a canned GraphQL response, so the pills show owner pictures and a pull request without a sign-in. Owner pictures load anonymously from github.com.
@MainActor
final class ReadmeScreenshotTests: XCTestCase {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/screenshots", isDirectory: true)

    func testMainWindow() async throws {
        guard ProcessInfo.processInfo.environment["GITBONSAI_README_SCREENSHOTS"] == "1" else { throw XCTSkip("set GITBONSAI_README_SCREENSHOTS=1 to render the README screenshots") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-readme-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = try garden(in: folder.appendingPathComponent("garden", isDirectory: true))
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let (main, window) = try await mainWindow(for: repo, caches: folder.appendingPathComponent("avatars-\(name)"), appearance: look)
            try await capture(window, to: Self.directory.appendingPathComponent("main-window-\(name).png"))
            window.close()
            _ = main
        }
    }

    /// Liquid Glass is composited by the window server only, so the window goes on screen and `screencapture` takes it as macOS shows it.
    private func capture(_ window: NSWindow, to url: URL) async throws {
        // Glass and the traffic lights look different in an inactive window, so the window takes the focus as it has while someone works in it.
        // The suite runs without an activation policy and never runs the app's event loop; the window turns active only once the app is regular and its events are handled.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        try await waitUntil {
            while let event = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            return NSApp.isActive && window.isKeyWindow
        }
        try await Task.sleep(for: .seconds(1))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l", String(window.windowNumber), url.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "screencapture needs the Screen Recording permission")
    }

    /// The window with the repository open, the tip of `feature/leaves` selected and its pull request shown.
    private func mainWindow(for repo: FixtureRepo, caches: URL, appearance: NSAppearance.Name) async throws -> (MainWindowController, NSWindow) {
        let suite = "app.gitbonsai.tests.\(UUID().uuidString)"
        let persistence = Persistence(defaults: UserDefaults(suiteName: suite)!)
        UserDefaults().removePersistentDomain(forName: suite)
        let settings = AppSettings(persistence: persistence)
        // The remotes are never reachable; a fetch when the window turns active would show its failure.
        settings.fetchOnActivation = false
        settings.autoFetchMinutes = 0
        let accounts = HostingAccounts(tokens: SignedIn(), providers: [GitHubProvider(transport: CannedGitHub())])
        let context = AppContext(persistence: persistence, settings: settings, pasteboard: Pasteboard(pasteboard: NSPasteboard(name: NSPasteboard.Name(suite))), trash: Trash(move: repo.moveToTrash), avatarCacheDirectory: caches, avatarTransport: URLSessionAvatarFetcher(), accounts: accounts, trace: TraceSink(subsystem: "app.gitbonsai.tests"), updater: nil)
        let main = MainWindowController(context: context, openSettings: { _ in })
        let window = try XCTUnwrap(main.window)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.setContentSize(CGSize(width: 1440, height: 900))
        window.layoutIfNeeded()
        main.titlebar.placeBesideTrafficLights()
        main.open(paths: [FilePath(repo.path)], activate: 0)
        try await waitUntil { main.tabs.active?.repository.map { !$0.context.model.loader.isLoading && $0.context.model.state.history.commitCount > 0 } ?? false }
        let tab = try XCTUnwrap(main.tabs.active?.repository)
        let leaves = try repo.objectName("feature/leaves")
        tab.history.select(row: try XCTUnwrap(tab.context.model.state.history.rowIndex(of: leaves)), scroll: true)
        try await waitUntil { tab.context.model.state.pullRequest(for: .localBranch("feature/leaves")) != nil }
        // Owner pictures and the commit details arrive after the pull request.
        try await Task.sleep(for: .seconds(3))
        return (main, window)
    }

    /// The fixture `scripts/launch-dev.sh` generates: main with a tag, a feature branch merged back and pushed again with its open pull request, and GitHub remotes `origin` and `upstream`.
    private func garden(in url: URL) throws -> FixtureRepo {
        let repo = try FixtureRepo(at: url)
        func commit(_ message: String, hoursAgo: Int) throws {
            let date = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(-Double(hoursAgo) * 3600))
            try repo.git(["add", "-A"])
            try repo.git(["commit", "-q", "-m", message], date: date)
        }
        try repo.write("README.md", "# Bonsai\n")
        try commit("Plant the seed", hoursAgo: 50)
        try repo.git("tag", "v0.1")
        try repo.git("checkout", "-q", "-b", "feature/leaves")
        try repo.write("Leaves.swift", "struct Leaf {\n\tlet color: String\n}\n")
        try commit("Grow the first leaves", hoursAgo: 30)
        try repo.git("checkout", "-q", "main")
        try repo.write("README.md", "# Bonsai\nA small tree.\n")
        try commit("Describe the tree", hoursAgo: 26)
        try repo.git(["merge", "-q", "--no-ff", "-m", "Merge feature/leaves", "feature/leaves"], date: ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(-20 * 3600)))
        try repo.git("checkout", "-q", "feature/leaves")
        try repo.write("Leaves.swift", "struct Leaf {\n\tlet color: String\n\tlet size: Int\n}\n")
        try commit("Measure the leaves", hoursAgo: 2)
        try repo.git("checkout", "-q", "main")
        try repo.git("remote", "add", "origin", "https://github.com/octocat/garden.git")
        try repo.git("remote", "add", "upstream", "https://github.com/github/garden.git")
        try repo.git("update-ref", "refs/remotes/origin/main", "main")
        try repo.git("update-ref", "refs/remotes/origin/feature/leaves", "feature/leaves")
        try repo.git("update-ref", "refs/remotes/upstream/main", "main~1")
        try repo.git("branch", "-q", "--set-upstream-to=origin/main", "main")
        try repo.git("branch", "-q", "--set-upstream-to=origin/feature/leaves", "feature/leaves")
        return repo
    }

    /// A signed-in GitHub account whose token only the canned transport sees.
    private struct SignedIn: TokenStore {
        func accounts() throws -> [HostingAccount] { [HostingAccount(service: .gitHub, login: "octocat")] }
        func credential(for account: HostingAccount) throws -> HostingCredential? { HostingCredential(accessToken: "readme-screenshots") }
        func save(_ credential: HostingCredential, for account: HostingAccount) throws {}
        func remove(_ account: HostingAccount) throws {}
    }

    /// GitHub's GraphQL answer to the pull request query: one open pull request for `octocat:feature/leaves`, none for other branches.
    private struct CannedGitHub: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let pullRequest = #"{"number": 42, "title": "Grow and measure the leaves", "url": "https://github.com/octocat/garden/pull/42", "state": "OPEN", "isDraft": false, "mergeable": "MERGEABLE", "updatedAt": "2026-12-01T10:00:00Z", "headRefName": "feature/leaves", "headRepositoryOwner": {"login": "octocat"}, "commits": {"nodes": [{"commit": {"statusCheckRollup": {"state": "SUCCESS"}}}]}}"#
            let body = #"{"data": {"repository": {"b0": {"nodes": [\#(pullRequest)]}, "b1": {"nodes": []}}}}"#
            return (Data(body.utf8), HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }
}
