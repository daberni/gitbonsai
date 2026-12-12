import CryptoKit
import Foundation

/// A folder of fixture repositories that is built once and kept in `.build/test-fixtures` between test runs; every test gets a copy of it, which costs a git call per working tree instead of the dozens that build it.
/// The cached build is keyed by the source file that builds it, the fixture support and the git version, so an edit to any of them builds it anew. `swift test --parallel` runs every test in its own process, so a cache per process would build it for every test.
package struct CachedFixture {
    /// The copy, a fresh folder of this test.
    package let base: URL
    /// What the build recorded, such as commit names.
    package let values: [String: String]

    /// A copy of the fixture `name` that `build` lays out in the folder it is given; `build` records what tests need to know about it in `values`.
    /// Paths of the build folder in git metadata, such as remote URLs and worktree links, are rewritten to the copy. `location` places the copy, for fixtures whose folder name shows; it replaces what is there.
    package init(_ name: String, at location: URL? = nil, file: StaticString = #filePath, build: (_ base: URL, _ values: inout [String: String]) throws -> Void) throws {
        TestGitEnvironment.isolate()
        let cached = try Self.cachedBuild(name, source: "\(file)", build: build)
        base = location ?? FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-\(name)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.removeItem(at: base)
        try FileManager.default.createDirectory(at: base.deletingLastPathComponent(), withIntermediateDirectories: true)
        // APFS clones the files instead of copying their bytes.
        try FileManager.default.copyItem(at: cached.appendingPathComponent("tree", isDirectory: true), to: base)
        values = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: cached.appendingPathComponent("values.json")))
        let builtAt = try String(contentsOf: cached.appendingPathComponent("root.txt"), encoding: .utf8)
        try Self.relocate(base, from: builtAt)
    }

    package func repo(_ relativePath: String) -> FixtureRepo {
        FixtureRepo(existing: base.appendingPathComponent(relativePath, isDirectory: true))
    }

    package func remove() {
        try? FileManager.default.removeItem(at: base)
    }

    // MARK: Cache

    private static let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let cacheFolder = packageRoot.appendingPathComponent(".build/test-fixtures", isDirectory: true)

    /// The cached build of `name`, built first when missing; parallel test processes may build it at once, and the first to finish keeps its build.
    private static func cachedBuild(_ name: String, source: String, build: (URL, inout [String: String]) throws -> Void) throws -> URL {
        let cached = cacheFolder.appendingPathComponent("\(name)-\(try key(source: source))", isDirectory: true)
        if FileManager.default.fileExists(atPath: cached.appendingPathComponent("values.json").path) { return cached }
        let building = cacheFolder.appendingPathComponent(".building-\(name)-\(UUID().uuidString)", isDirectory: true)
        let tree = building.appendingPathComponent("tree", isDirectory: true)
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: building) }
        var values: [String: String] = [:]
        try build(tree, &values)
        try tree.path.write(to: building.appendingPathComponent("root.txt"), atomically: false, encoding: .utf8)
        // Written last: its presence marks a complete build.
        try JSONEncoder().encode(values).write(to: building.appendingPathComponent("values.json"))
        do {
            try FileManager.default.moveItem(at: building, to: cached)
        } catch where FileManager.default.fileExists(atPath: cached.appendingPathComponent("values.json").path) {
            // Another process cached the same build first.
        }
        // Builds from earlier sources are not used again.
        let outdated = (try? FileManager.default.contentsOfDirectory(atPath: cacheFolder.path)) ?? []
        for entry in outdated where entry.hasPrefix("\(name)-") && entry != cached.lastPathComponent {
            try? FileManager.default.removeItem(at: cacheFolder.appendingPathComponent(entry))
        }
        return cached
    }

    /// The builder's source file, the fixture support and the git version.
    private static func key(source: String) throws -> String {
        var hash = SHA256()
        let support = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for file in [URL(fileURLWithPath: source), support.appendingPathComponent("CachedFixture.swift"), support.appendingPathComponent("FixtureRepo.swift")] {
            hash.update(data: try Data(contentsOf: file))
        }
        hash.update(data: Data(gitVersion.utf8))
        return hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static let gitVersion: String = {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: TestGitEnvironment.gitPath.string)
        process.arguments = ["--version"]
        let output = Pipe()
        process.standardOutput = output
        try? process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }()

    // MARK: Relocation

    /// Git metadata names the build folder: remote URLs and alternates in `config` and `objects/info/alternates`, linked worktrees in `gitdir` and their `.git` files. Those point at the copy afterwards.
    /// The indexes hold the built files' stat data, which commands such as `reset --keep` trust without refreshing, so every working tree refreshes its index.
    private static func relocate(_ base: URL, from builtAt: String) throws {
        let builtPaths = [builtAt, URL(fileURLWithPath: builtAt).resolvingSymlinksInPath().path]
        let newPaths = [base.path, base.resolvingSymlinksInPath().path]
        let metadata: Set<String> = ["config", "gitdir", ".git", "alternates"]
        var workingTrees: [URL] = []
        let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = walker?.nextObject() as? URL {
            if url.lastPathComponent == "objects" || url.lastPathComponent == "refs" || url.lastPathComponent == "logs" {
                walker?.skipDescendants()
                continue
            }
            guard metadata.contains(url.lastPathComponent), (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                if url.lastPathComponent == ".git" { workingTrees.append(url.deletingLastPathComponent()) }
                continue
            }
            if url.lastPathComponent == ".git" { workingTrees.append(url.deletingLastPathComponent()) }
            var text = try String(contentsOf: url, encoding: .utf8)
            let original = text
            // The resolved path first: it contains the other one only when there is no symlink.
            for (built, new) in zip(builtPaths, newPaths).reversed() { text = text.replacingOccurrences(of: built, with: new) }
            if text != original { try text.write(to: url, atomically: false, encoding: .utf8) }
        }
        for tree in workingTrees {
            // `--unmerged` keeps a fixture stopped in a merge from failing the refresh.
            _ = try FixtureRepo(existing: tree).git("update-index", "-q", "--unmerged", "--refresh")
        }
    }
}
