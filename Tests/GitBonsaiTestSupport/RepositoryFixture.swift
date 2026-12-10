import Foundation
import GitEngine

/// A repository with several refs and worktrees: main checked out with three commits and an upstream, feature with its own commit and upstream, other checked out in a second worktree, a tag and a stash.
package struct RepositoryFixture {
    package let repo: FixtureRepo
    package let origin: FixtureRepo
    package let root: ObjectName
    package let tagged: ObjectName
    package let head: ObjectName
    package let feature: ObjectName
    package let worktreePath: String

    /// Built once per test process; every fixture is a copy of it, which costs four git calls instead of the thirty that build it.
    nonisolated(unsafe) private static let template: Result<RepositoryFixture, Error> = Result { try RepositoryFixture(buildingIn: FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-template-\(UUID().uuidString)", isDirectory: true)) }

    package init() throws {
        let template = try Self.template.get()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-repository-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.copyItem(at: template.repo.url.deletingLastPathComponent(), to: base)
        origin = FixtureRepo(existing: base.appendingPathComponent("origin.git"))
        repo = FixtureRepo(existing: base.appendingPathComponent("repo"))
        worktreePath = base.appendingPathComponent("wt").path
        root = template.root
        tagged = template.tagged
        head = template.head
        feature = template.feature
        // The copy still names the template's folders in the remote URL and in the worktree links, and its indexes hold the template files' stat data, which commands such as `reset --keep` trust without refreshing.
        try repo.git("remote", "set-url", "origin", origin.path)
        try repo.git("worktree", "repair", worktreePath)
        try repo.git("update-index", "-q", "--refresh")
        try FixtureRepo(existing: URL(fileURLWithPath: worktreePath)).git("update-index", "-q", "--refresh")
    }

    private init(buildingIn base: URL) throws {
        origin = try FixtureRepo(at: base.appendingPathComponent("origin.git"))
        try origin.git("config", "receive.denyCurrentBranch", "ignore")
        repo = try FixtureRepo(at: base.appendingPathComponent("repo"))
        root = try repo.commit("c1", file: "one.txt")
        tagged = try repo.commit("c2", file: "two.txt")
        head = try repo.commit("c3", file: "three.txt")
        try repo.git("remote", "add", "origin", origin.path)
        try repo.git("push", "-q", "-u", "origin", "main")
        try repo.git("tag", "v1", tagged)
        try repo.git("switch", "-q", "-c", "feature", root)
        feature = try repo.commit("f1", file: "feature.txt")
        try repo.git("push", "-q", "-u", "origin", "feature")
        try repo.git("switch", "-q", "main")
        try repo.git("branch", "other")
        worktreePath = base.appendingPathComponent("wt").path
        try repo.git("worktree", "add", "-q", worktreePath, "other")
        try repo.write("one.txt", "changed\n")
        try repo.git("stash", "-q")
    }

    package func remove() {
        try? FileManager.default.removeItem(at: repo.url.deletingLastPathComponent())
    }
}
