import Foundation
import GitEngine

/// A bare remote with `main` and `feature`; the clone tracks `main` and works on `work`, so `main` is not HEAD.
package struct TrackingFixture {
    package let remote: URL
    package let repo: FixtureRepo
    package let base: ObjectName

    private let copy: CachedFixture

    package init() throws {
        copy = try CachedFixture("tracking") { folder, values in
            let seed = try FixtureRepo(at: folder.appendingPathComponent("seed"))
            defer { seed.remove() }
            values["base"] = try seed.commit("base").description
            try seed.git("branch", "feature")
            let remote = folder.appendingPathComponent("remote.git", isDirectory: true)
            try seed.git("clone", "-q", "--bare", seed.path, remote.path)
            let repo = try FixtureRepo(at: folder.appendingPathComponent("repo"))
            try repo.git("remote", "add", "origin", remote.path)
            try repo.git("fetch", "-q", "origin")
            try repo.git("switch", "-q", "-c", "main", "--track", "origin/main")
            try repo.git("switch", "-q", "-c", "work")
        }
        remote = copy.base.appendingPathComponent("remote.git", isDirectory: true)
        repo = copy.repo("repo")
        base = ObjectName(copy.values["base"]!)
    }

    package func remove() {
        copy.remove()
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
