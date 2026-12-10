import Foundation
import GitEngine

/// A bare remote with `main` and `feature`; the clone tracks `main` and works on `work`, so `main` is not HEAD.
package struct TrackingFixture {
    package let remote: URL
    package let repo: FixtureRepo
    package let base: ObjectName

    package init() throws {
        let seed = try FixtureRepo(name: "seed")
        defer { seed.remove() }
        base = try seed.commit("base")
        try seed.git("branch", "feature")
        remote = FileManager.default.temporaryDirectory.appendingPathComponent("gitbonsai-remote-\(UUID().uuidString).git", isDirectory: true)
        try seed.git("clone", "-q", "--bare", seed.path, remote.path)

        repo = try FixtureRepo()
        try repo.git("remote", "add", "origin", remote.path)
        try repo.git("fetch", "-q", "origin")
        try repo.git("switch", "-q", "-c", "main", "--track", "origin/main")
        try repo.git("switch", "-q", "-c", "work")
    }

    package func remove() {
        repo.remove()
        try? FileManager.default.removeItem(at: remote)
    }

    /// Moves `branch` on the remote one commit ahead and fetches it.
    @discardableResult
    package func advanceRemote(_ branch: String) throws -> ObjectName {
        let other = try FixtureRepo(name: "other")
        defer { other.remove() }
        try other.git("remote", "add", "origin", remote.path)
        try other.git("fetch", "-q", "origin")
        try other.git("switch", "-q", "-C", branch, "origin/\(branch)")
        let tip = try other.commit("remote work on \(branch)", file: "remote.txt")
        try other.git("push", "-q", "origin", branch)
        try repo.git("fetch", "-q", "origin")
        return tip
    }
}
