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

    private let copy: CachedFixture

    package init() throws {
        copy = try CachedFixture("repository") { base, values in
            let origin = try FixtureRepo(at: base.appendingPathComponent("origin.git"))
            try origin.git("config", "receive.denyCurrentBranch", "ignore")
            let repo = try FixtureRepo(at: base.appendingPathComponent("repo"))
            let root = try repo.commit("c1", file: "one.txt")
            let tagged = try repo.commit("c2", file: "two.txt")
            values["root"] = root.description
            values["tagged"] = tagged.description
            values["head"] = try repo.commit("c3", file: "three.txt").description
            try repo.git("remote", "add", "origin", origin.path)
            try repo.git("push", "-q", "-u", "origin", "main")
            try repo.git("tag", "v1", tagged)
            try repo.git("switch", "-q", "-c", "feature", root)
            values["feature"] = try repo.commit("f1", file: "feature.txt").description
            try repo.git("push", "-q", "-u", "origin", "feature")
            try repo.git("switch", "-q", "main")
            try repo.git("branch", "other")
            try repo.git("worktree", "add", "-q", base.appendingPathComponent("wt").path, "other")
            try repo.write("one.txt", "changed\n")
            try repo.git("stash", "-q")
        }
        origin = copy.repo("origin.git")
        repo = copy.repo("repo")
        worktreePath = copy.base.appendingPathComponent("wt").path
        root = ObjectName(copy.values["root"]!)
        tagged = ObjectName(copy.values["tagged"]!)
        head = ObjectName(copy.values["head"]!)
        feature = ObjectName(copy.values["feature"]!)
    }

    package func remove() {
        copy.remove()
    }
}
