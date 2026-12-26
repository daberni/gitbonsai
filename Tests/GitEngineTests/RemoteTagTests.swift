import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

final class RemoteTagTests: XCTestCase {
    /// A bare remote with one commit, the clone under test, and a second clone that changes the remote's tags on its own.
    private struct Setup {
        let remote: FixtureRepo
        let local: FixtureRepo
        let other: FixtureRepo
        let base: ObjectName
        var bare: String { remote.path + "/bare.git" }

        func remove() { [remote, local, other].forEach { $0.remove() } }
    }

    private func setUpRemote() throws -> Setup {
        let remote = try FixtureRepo(name: "remote")
        let base = try remote.commit("base")
        let bare = remote.path + "/bare.git"
        try remote.git("clone", "-q", "--bare", remote.path, bare)
        let local = try FixtureRepo(name: "local")
        let other = try FixtureRepo(name: "other")
        for clone in [local, other] {
            try clone.git("remote", "add", "origin", bare)
            try clone.git("fetch", "-q", "origin")
            try clone.git("reset", "-q", "--hard", "origin/main")
        }
        return Setup(remote: remote, local: local, other: other, base: base)
    }

    private func states(of repository: Repository, against remote: Remote) async throws -> [String: TagSyncState] {
        let listing = try await repository.refListing()
        let states = Repository.compareTags(local: listing.tags, otherLocal: listing.otherTags, remote: try await repository.remoteTags(on: remote))
        return Dictionary(uniqueKeysWithValues: states.map { ($0.key.shortName, $0.value) })
    }

    func testEachTagGetsItsStateAgainstTheRemote() async throws {
        let setup = try setUpRemote()
        defer { setup.remove() }
        let local = setup.local, other = setup.other
        let second = try other.commit("second")
        try other.git("push", "-q", "origin", "main")
        try local.git("fetch", "-q", "origin")

        try local.git("tag", "pushed-light", setup.base)
        try local.git("tag", "-a", "pushed-annotated", "-m", "pushed", setup.base)
        try local.git("tag", "moved-here", setup.base)
        try local.git("tag", "-a", "moved-there", "-m", "there", setup.base)
        try local.git("tag", "kind", setup.base)
        try local.git("push", "-q", "origin", "refs/tags/*")
        try local.git("tag", "local-only", setup.base)
        try local.git("tag", "-f", "moved-here", second)

        try other.git("fetch", "-q", "origin", "refs/tags/*:refs/tags/*")
        try other.git("tag", "-f", "-a", "moved-there", "-m", "moved", second)
        // Same name and commit, but an annotated tag object on the remote against a lightweight ref here.
        try other.git("tag", "-f", "-a", "kind", "-m", "annotated now", setup.base)
        try other.git("tag", "-a", "remote-only", "-m", "not fetched", second)
        try other.git("push", "-q", "-f", "origin", "refs/tags/*")

        let states = try await states(of: local.repository, against: "origin")
        XCTAssertEqual(states["pushed-light"], .same)
        XCTAssertEqual(states["pushed-annotated"], .same, "an annotated tag compares by its tag object, not by the peeled entry")
        XCTAssertEqual(states["local-only"], .localOnly)

        let annotatedHere = try local.objectName("refs/tags/kind")
        let annotatedThere = try other.objectName("refs/tags/kind")
        guard case .differs(let kindLocal, let kindRemote) = states["kind"] else { return XCTFail("kind: \(String(describing: states["kind"]))") }
        XCTAssertEqual([kindLocal.object, kindLocal.commit], [annotatedHere, setup.base])
        XCTAssertEqual(kindRemote, RemoteTag(object: annotatedThere, commit: setup.base))

        guard case .differs(let hereLocal, let hereRemote) = states["moved-here"] else { return XCTFail("moved-here: \(String(describing: states["moved-here"]))") }
        XCTAssertEqual([hereLocal.object, hereLocal.commit], [second, second])
        XCTAssertEqual(hereRemote, RemoteTag(object: setup.base, commit: setup.base))
        guard case .differs(let movedLocal, let movedRemote) = states["moved-there"] else { return XCTFail("moved-there: \(String(describing: states["moved-there"]))") }
        XCTAssertEqual(movedLocal.commit, setup.base)
        XCTAssertEqual(movedRemote.commit, second, "the remote's annotated tag is peeled to its commit")
        XCTAssertEqual(movedRemote.object, try other.objectName("refs/tags/moved-there"))

        guard case .remoteOnly(let remoteOnly) = states["remote-only"] else { return XCTFail("remote-only: \(String(describing: states["remote-only"]))") }
        XCTAssertEqual(remoteOnly.commit, second)
        XCTAssertEqual(states.count, 7)
    }

    func testATagOfATreeIsNotTakenForOneOnlyOnTheRemote() async throws {
        let setup = try setUpRemote()
        defer { setup.remove() }
        let tree = try setup.local.objectName("HEAD^{tree}")
        try setup.local.git("tag", "tree-tag", tree)
        try setup.local.git("push", "-q", "origin", "refs/tags/tree-tag")

        let states = try await states(of: setup.local.repository, against: "origin")
        XCTAssertEqual(states["tree-tag"], .same)
    }

    func testFetchTagBringsOnlyThatTag() async throws {
        let setup = try setUpRemote()
        defer { setup.remove() }
        let second = try setup.other.commit("second")
        try setup.other.git("push", "-q", "origin", "main")
        try setup.other.git("tag", "-a", "wanted", "-m", "wanted", second)
        try setup.other.git("tag", "unwanted", second)
        try setup.other.git("push", "-q", "origin", "refs/tags/*")
        let repo = setup.local.repository

        try await repo.fetch(.tag(.tag("wanted"), remote: "origin"))
        XCTAssertEqual(try setup.local.git("tag"), "wanted")
        XCTAssertEqual(try setup.local.git("cat-file", "-t", "wanted"), "tag")
        XCTAssertEqual(try setup.local.objectName("wanted^{commit}"), second)
        let states = try await states(of: repo, against: "origin")
        XCTAssertEqual(states["wanted"], .same)
    }

    func testFetchTagDoesNotOverwriteADifferingLocalTag() async throws {
        let setup = try setUpRemote()
        defer { setup.remove() }
        let second = try setup.other.commit("second")
        try setup.other.git("push", "-q", "origin", "main")
        try setup.other.git("tag", "v1", second)
        try setup.other.git("push", "-q", "origin", "refs/tags/v1")
        try setup.local.git("tag", "v1", setup.base)

        do {
            try await setup.local.worktree.repository.fetch(.tag(.tag("v1"), remote: "origin"))
            XCTFail("fetching over a differing tag must fail")
        } catch is GitError {}
        XCTAssertEqual(try setup.local.objectName("v1"), setup.base)
    }

    func testAMissingRemoteFailsInsteadOfReportingStates() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("first")
        try fixture.git("tag", "v1")
        try fixture.git("remote", "add", "gone", fixture.path + "/does-not-exist.git")

        do {
            _ = try await fixture.worktree.repository.remoteTags(on: "gone")
            XCTFail("an unreachable remote must not produce states")
        } catch let error as GitError {
            XCTAssertNotEqual(error.kind, .timedOut)
        }
    }

    func testARemoteThatDoesNotAnswerTimesOutWithoutWaiting() async throws {
        let setup = try setUpRemote()
        defer { setup.remove() }
        // upload-pack keeps the connection open without saying anything, and its sleep holds git's stderr after git is stopped.
        try setup.local.git("config", "remote.origin.uploadpack", "sleep 5; git-upload-pack")

        let start = Date()
        do {
            _ = try await setup.local.worktree.repository.remoteTags(on: "origin", timeout: .milliseconds(300))
            XCTFail("a silent remote must time out")
        } catch let error as GitError {
            XCTAssertEqual(error.kind, .timedOut, error.description)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    /// A caller that stops waiting stops git too, instead of leaving it to run until the timeout.
    func testTheLookupEndsWhenTheCallerIsCancelled() async throws {
        let setup = try setUpRemote()
        defer { setup.remove() }
        try setup.local.git("config", "remote.origin.uploadpack", "sleep 30; git-upload-pack")
        let repository = setup.local.worktree.repository
        let started = ContinuousClock.now
        let call = Task { try await repository.remoteTags(on: "origin", timeout: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(300))
        call.cancel()
        do {
            _ = try await call.value
            XCTFail("a cancelled call must throw")
        } catch is CancellationError {}
        XCTAssertLessThan(started.duration(to: .now), .seconds(5))
    }
}
