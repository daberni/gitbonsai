import Foundation
import GitEngine
import GraphLayout
import System
import TextViewerModel

/// The benchmarks with the budget AGENTS.md sets for each. Inputs are built inside each benchmark, so a filtered run prepares only what it measures.
/// Engine work runs in this process; what the app itself does is measured in the app, from its signposts.
enum Cases {
    static let syntheticCommits = 100_000
    static let syntheticBranches = 8
    static let changedFiles = 10_000

    static var all: [Benchmark] {
        [historyOpen, layout, search, fileListFirstRows, blobSides, textOpen, textHighlight]
    }

    /// The app opening the synthetic repository with its commit-graph, until the first 300 history rows are laid out (`repository.open`).
    private static var historyOpen: Benchmark {
        var benchmark = Benchmark.timed("history.open300", budget: .milliseconds(100), iterations: 5) {
            let url = try await Fixtures.syntheticRepository(commits: syntheticCommits, branches: syntheticBranches)
            return try await AppRun.interval("repository.open", repository: url)
        }
        benchmark.launchesApp = true
        return benchmark
    }

    private static var layout: Benchmark {
        Benchmark("layout.100k", budget: .seconds(2), iterations: 5) { warmup, iterations in
            let commits = Fixtures.syntheticHistory(count: syntheticCommits, strands: syntheticBranches)
            return try await Benchmark.clocked("", budget: nil) {
                var layout = GraphLayout()
                layout.append(contentsOf: commits)
            }.run(warmup, iterations)
        }
    }

    /// A search that matches nothing scans every field of 100k commits, the slowest case of typing into the search.
    private static var search: Benchmark {
        Benchmark("search.100k.miss", budget: .milliseconds(300), iterations: 5) { warmup, iterations in
            let commits = Fixtures.searchableHistory(count: syntheticCommits)
            guard let search = CommitSearch("zzz-not-there") else { throw FixtureError("no search") }
            return try await Benchmark.clocked("", budget: nil) {
                _ = search.matchingIndices(in: commits, range: 0..<commits.count, refNames: [:])
            }.run(warmup, iterations)
        }
    }

    /// The app showing a commit that changes 10,000 files, from handing the rows to the detail panel's list until the list draws them (`files.load`).
    private static var fileListFirstRows: Benchmark {
        var benchmark = Benchmark.timed("files.10k.firstRows", budget: .milliseconds(100), iterations: 5) {
            let url = try await Fixtures.wideCommit(files: changedFiles)
            return try await AppRun.interval("files.load", repository: url)
        }
        benchmark.launchesApp = true
        return benchmark
    }

    static let blobFiles = 50

    /// Both sides of 50 staged files one after another, as going through a list of images reads them: size, then content, from HEAD and from the index at the same time.
    private static var blobSides: Benchmark {
        Benchmark.timed("blobs.50files.sides", budget: nil, iterations: 5) {
            let url = try await Fixtures.wideCommit(files: changedFiles)
            let worktree = try await Worktree.open(containing: FilePath(url.path))
            let start = ContinuousClock.now
            for index in 0..<blobFiles {
                let path = "Sources/Module\(index / 100)/File\(index).swift"
                async let old = side("HEAD:\(path)", of: worktree)
                async let new = side(":\(path)", of: worktree)
                guard try await old == new else { throw FixtureError("the sides of \(path) differ") }
            }
            return start.duration(to: .now)
        }
    }

    private static func side(_ name: Revision, of worktree: Worktree) async throws -> Data {
        guard let size = await worktree.blobSize(at: .object(name)) else { throw FixtureError("no blob \(name)") }
        let content = try await worktree.blobData(at: .object(name))
        guard content.count == size else { throw FixtureError("\(name) is not \(size) bytes") }
        return content
    }

    static let largeFileLines = 100_000

    /// Opening a 100k-line file in the text viewer's model: decoding its bytes and indexing its lines, what happens before the first lines can show.
    private static var textOpen: Benchmark {
        Benchmark("text.open100k", budget: .milliseconds(100), iterations: 5) { warmup, iterations in
            let data = Fixtures.largeSourceFile(lines: largeFileLines)
            return try await Benchmark.clocked("", budget: nil) {
                _ = TextDocument(data: data)
            }.run(warmup, iterations)
        }
    }

    /// Colours for the first screen of a 100k-line Swift file: tree-sitter parses the whole file off the main thread, then the first 300 lines are queried.
    private static var textHighlight: Benchmark {
        Benchmark.timed("text.highlight100k.first300", budget: nil, iterations: 5) {
            let document = TextDocument(data: Fixtures.largeSourceFile(lines: largeFileLines))
            let start = ContinuousClock.now
            guard let highlighter = await SyntaxHighlighter.make(for: document, language: .swift) else { throw FixtureError("no highlighter") }
            let firstScreen = NSRange(location: 0, length: NSMaxRange(document.range(ofLine: 299)))
            _ = await highlighter.spans(in: firstScreen)
            return start.duration(to: .now)
        }
    }
}
