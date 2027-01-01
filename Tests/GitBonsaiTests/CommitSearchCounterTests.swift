import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsai
@testable import GitBonsaiCore

@MainActor
final class CommitSearchCounterTests: XCTestCase {
    /// The history is longer than what one pass reads, and only its oldest commit matches.
    func testASearchStillReadingDoesNotSayThereAreNoMatches() async throws {
        let repo = try FixtureRepo()
        defer { repo.remove() }
        let script = (1...20_001).map { number in
            let message = number == 1 ? "needle" : "commit \(number)"
            return "commit refs/heads/long\ncommitter T <t@example.com> \(1_700_000_000 + number) +0000\ndata \(message.utf8.count)\n\(message)\n"
        }
        let file = repo.url.appendingPathComponent(".git/import")
        try script.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["-C", repo.path, "fast-import", "--quiet"]
        git.standardInput = try FileHandle(forReadingFrom: file)
        try git.run()
        git.waitUntilExit()
        try repo.git("checkout", "-q", "long")
        let tab = TabFixture(repo)
        defer { tab.context.lifecycle.close() }
        try await tab.load()

        let search = CommitSearchViewModel(state: tab.controller.viewModel.state)
        var counters: [SearchCounter] = []
        search.onChange = { search.counter.map { counters.append($0) } }
        search.setQuery("needle")
        try await waitUntil { search.counter == .matches(1) }
        XCTAssertFalse(counters.contains(.noMatches))

        search.setQuery("nowhere")
        try await waitUntil { search.counter == .noMatches }
    }
}
