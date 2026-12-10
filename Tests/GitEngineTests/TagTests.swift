import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

final class TagTests: XCTestCase {
    private func tagExists(_ fixture: FixtureRepo, _ name: String) -> Bool {
        (try? fixture.git("rev-parse", "-q", "--verify", "refs/tags/\(name)")) != nil
    }

    func testListsAnnotatedAndLightweightTagsNewestFirstWithTheirCommits() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let first = try fixture.commit("first commit")
        let second = try fixture.commit("second commit")
        try fixture.git("tag", "light", first)
        try fixture.git(["-c", "user.name=Fixture", "tag", "-a", "v1.0", "-m", "Release 1.0\n\nNotes", second.rawValue])
        try fixture.git("tag", "-a", "nested", "-m", "points at a tag", "v1.0")
        // A tag of a blob has no commit to show.
        let blob = try fixture.objectName("HEAD:file.txt")
        try fixture.git("tag", "blob-tag", blob)
        let repo = fixture.worktree
        try await repo.repository.createTag(.tag("later"), at: first.revision, message: "Later")

        let tags = try await repo.repository.refListing().tags.sorted { $0.date > $1.date }
        let byName = Dictionary(uniqueKeysWithValues: tags.map { ($0.name, $0) })
        XCTAssertEqual(Set(byName.keys), ["light", "v1.0", "nested", "later"])
        XCTAssertEqual(byName["light"]?.isAnnotated, false)
        XCTAssertEqual(byName["light"]?.commit, first)
        XCTAssertEqual(byName["light"]?.subject, "first commit")
        XCTAssertEqual(byName["v1.0"]?.isAnnotated, true)
        XCTAssertEqual(byName["v1.0"]?.commit, second, "an annotated tag is peeled to its commit")
        XCTAssertEqual(byName["v1.0"]?.subject, "Release 1.0")
        XCTAssertEqual(byName["nested"]?.commit, second)
        XCTAssertEqual(tags.map(\.date), tags.map(\.date).sorted(by: >), "newest first")
        XCTAssertGreaterThan(try XCTUnwrap(byName["later"]?.date), try XCTUnwrap(byName["light"]?.date), "an annotated tag carries its own date")
    }

    func testDeleteLocalTagKeepsTheCommitAndOtherTags() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let commit = try fixture.commit("first")
        try fixture.git("tag", "gone", commit)
        try fixture.git("tag", "-a", "kept", "-m", "kept", commit)
        let repo = fixture.worktree

        try await repo.repository.deleteTag(.tag("gone"))
        XCTAssertFalse(tagExists(fixture, "gone"))
        XCTAssertTrue(tagExists(fixture, "kept"))
        XCTAssertEqual(try fixture.objectName("HEAD"), commit)

        do {
            try await repo.repository.deleteTag(.tag("gone"))
            XCTFail("deleting a missing tag must fail")
        } catch let error as GitError {
            XCTAssertTrue(error.stderr.contains("not found"), error.stderr)
        }
    }

    func testPushAndDeleteOnTheRemoteLeaveTheLocalTag() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let remote = try FixtureRepo(name: "remote")
        defer { remote.remove() }
        try remote.git("config", "receive.denyCurrentBranch", "ignore")
        let commit = try fixture.commit("first")
        try fixture.git("tag", "-a", "v1", "-m", "one", commit)
        try fixture.git("remote", "add", "origin", remote.path)
        let repo = fixture.worktree
        let remotes = try await repo.repository.remotes().map(\.name)
        XCTAssertEqual(remotes, ["origin"])

        try await repo.repository.push(.tag(.tag("v1"), remote: "origin", force: false))
        XCTAssertEqual(try remote.objectName("v1^{commit}"), commit)
        XCTAssertEqual(try remote.git("cat-file", "-t", "v1"), "tag", "the annotated tag object travels, not only the commit")
        XCTAssertFalse((try? remote.git("rev-parse", "-q", "--verify", "refs/heads/main")) != nil, "only the tag is pushed")

        try await repo.repository.push(.delete(.tag("v1"), remote: "origin"))
        XCTAssertFalse(tagExists(remote, "v1"))
        XCTAssertTrue(tagExists(fixture, "v1"))
    }
}
