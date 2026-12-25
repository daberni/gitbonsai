import GitBonsaiTestSupport
import GitEngine
import XCTest
@testable import GitBonsaiCore

@MainActor
final class CheckoutCarryTests: XCTestCase {
    private func currentBranch(_ fixture: FixtureRepo) throws -> String {
        try fixture.git("rev-parse", "--abbrev-ref", "HEAD")
    }

    private func contents(_ fixture: FixtureRepo, _ path: String) throws -> String {
        try String(contentsOf: fixture.url.appendingPathComponent(path), encoding: .utf8)
    }

    private func installPostCheckoutHook(_ script: String, in fixture: FixtureRepo) throws {
        let hook = fixture.url.appendingPathComponent(".git/hooks/post-checkout")
        try ("#!/bin/sh\n" + script + "\n").write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    }

    func testLocalChangesComeAlongEvenWhereGitAloneWouldRefuse() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", file: "shared.txt", contents: "one\ntwo\nthree\n")
        try fixture.git("switch", "-q", "-c", "feature")
        try fixture.commit("feature edit", file: "shared.txt", contents: "one\ntwo\nthree\nfour\n")
        try fixture.git("switch", "-q", "main")
        try fixture.write("shared.txt", "ONE\ntwo\nthree\n")
        try fixture.write("staged.txt", "staged\n")
        try fixture.git("add", "staged.txt")
        try fixture.write("untracked.txt", "new\n")
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }

        try await loaded.checkout.run(.localBranch(.localBranch("feature")))
        XCTAssertEqual(try currentBranch(fixture), "feature")
        XCTAssertEqual(try contents(fixture, "shared.txt"), "ONE\ntwo\nthree\nfour\n", "the edit merges onto the target's version")
        XCTAssertEqual(try contents(fixture, "untracked.txt"), "new\n")
        XCTAssertEqual(try fixture.git("diff", "--cached", "--name-only"), "staged.txt", "staged changes stay staged")
        XCTAssertEqual(try fixture.git("stash", "list"), "")
    }

    func testConflictingCarriedChangesStayInTheStash() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", file: "shared.txt", contents: "one\n")
        try fixture.git("switch", "-q", "-c", "feature")
        try fixture.commit("feature edit", file: "shared.txt", contents: "two\n")
        try fixture.git("switch", "-q", "main")
        try fixture.write("shared.txt", "dirty\n")
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }

        let outcome = try await loaded.checkout.run(.localBranch(.localBranch("feature")))
        let left = try XCTUnwrap(outcome, "popping the edit onto feature's version must conflict")

        XCTAssertEqual(try currentBranch(fixture), "feature", "the switch itself happened")
        XCTAssertEqual(try fixture.git("stash", "list", "--format=%gs"), "On main: \(left.stash)")
        XCTAssertEqual(left.stash, "GitBonsai: changes when switching to feature")
        XCTAssertEqual(left.conflictedPaths, ["shared.txt"])
        XCTAssertNil(left.restoreError)
        XCTAssertTrue(try contents(fixture, "shared.txt").contains("<<<<<<<"), "the conflict is in the working tree")
    }

    func testFailedSwitchRestoresTheChanges() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base")
        try fixture.write("file.txt", "dirty\n")
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }

        do {
            try await loaded.checkout.run(.localBranch(.localBranch("missing")))
            XCTFail("there is no branch to switch to")
        } catch is GitError {}
        XCTAssertEqual(try currentBranch(fixture), "main")
        XCTAssertEqual(try contents(fixture, "file.txt"), "dirty\n")
        XCTAssertEqual(try fixture.git("stash", "list"), "")
    }

    /// The staged line conflicts with feature's version while the working tree's edit does not. A staged edit that merely sits next to feature's change is not enough: newer git versions merge it into the index.
    func testStagedChangesComeBackUnstagedWhenTheIndexCannotBeRestored() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", file: "shared.txt", contents: "one\ntwo\nthree\nfour\n")
        try fixture.git("switch", "-q", "-c", "feature")
        try fixture.commit("feature edits the last line", file: "shared.txt", contents: "one\ntwo\nthree\nFOUR\n")
        try fixture.git("switch", "-q", "main")
        try fixture.write("shared.txt", "one\ntwo\nthree\nstaged\n")
        try fixture.git("add", "shared.txt")
        try fixture.write("shared.txt", "ONE\ntwo\nthree\nfour\n")
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }

        try await loaded.checkout.run(.localBranch(.localBranch("feature")))

        XCTAssertEqual(try currentBranch(fixture), "feature")
        XCTAssertEqual(try contents(fixture, "shared.txt"), "ONE\ntwo\nthree\nFOUR\n")
        XCTAssertEqual(try fixture.git("status", "--porcelain"), " M shared.txt")
        XCTAssertEqual(try fixture.git("stash", "list"), "")
    }

    /// The hook stashes another file after the switch, moving the carry stash to a new selector.
    func testCheckoutRestoresItsOwnStashAfterTheSelectorMoves() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base")
        try fixture.git("branch", "feature")
        try fixture.write("file.txt", "my edit\n")
        try installPostCheckoutHook("""
        echo newer > newer.txt
        git stash push --include-untracked -m newer
        """, in: fixture)
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }

        try await loaded.checkout.run(.localBranch(.localBranch("feature")))

        XCTAssertEqual(try currentBranch(fixture), "feature")
        XCTAssertEqual(try contents(fixture, "file.txt"), "my edit\n")
        XCTAssertEqual(try fixture.git("stash", "list", "--format=%gs"), "On feature: newer")
        XCTAssertEqual(try fixture.git("show", "stash@{0}^3:newer.txt"), "newer")
    }

    func testCheckoutReportsAnUntrackedCollisionAsARestoreFailure() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base")
        try fixture.git("switch", "-q", "-c", "feature")
        try fixture.commit("feature tracks the path", file: "collision.txt", contents: "tracked\n")
        try fixture.git("switch", "-q", "main")
        try fixture.write("collision.txt", "my untracked file\n")
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }

        let outcome = try await loaded.checkout.run(.localBranch(.localBranch("feature")))
        let left = try XCTUnwrap(outcome, "the tracked file prevents restoring the untracked file")

        let restoreError = try XCTUnwrap(left.restoreError as? GitError)
        XCTAssertTrue(restoreError.stderr.contains("could not restore untracked files from stash"), restoreError.stderr)
        XCTAssertEqual(left.stash, "GitBonsai: changes when switching to feature")
        XCTAssertEqual(try fixture.git("stash", "list", "--format=%gs"), "On main: \(left.stash)")
        XCTAssertEqual(try currentBranch(fixture), "feature")
        XCTAssertEqual(loaded.state.currentBranch, .localBranch("feature"))
        XCTAssertEqual(try fixture.git("ls-files", "--unmerged"), "")
        XCTAssertEqual(try contents(fixture, "collision.txt"), "tracked\n")
        XCTAssertEqual(try fixture.git("show", "stash@{0}^3:collision.txt"), "my untracked file")
    }

    /// The hook fails the switch and recreates an untracked file before checkout can restore it.
    func testAFailedPutBackNamesTheStashThatKeepsTheChanges() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base")
        try fixture.git("branch", "topic")
        try installPostCheckoutHook("echo hook > untracked.txt\nexit 1", in: fixture)
        try fixture.write("untracked.txt", "new\n")
        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }

        let told = LeftInStashSpy()
        let checkout = loaded.checkout
        checkout.delegate = told

        do {
            try await checkout.run(.localBranch(.localBranch("topic")))
            XCTFail("the hook fails the switch")
        } catch let switchError as GitError {
            XCTAssertEqual(switchError.arguments, ["switch", "topic"])
            XCTAssertEqual(switchError.exitCode, 1)
        }
        let left = try XCTUnwrap(told.left, "the failed switch still says where the changes are")
        let restoreError = try XCTUnwrap(left.restoreError as? GitError)
        XCTAssertTrue(restoreError.stderr.contains("could not restore untracked files from stash"), restoreError.stderr)
        XCTAssertEqual(left.stash, "GitBonsai: changes when switching to topic")
        XCTAssertEqual(try fixture.git("stash", "list", "--format=%gs"), "On main: \(left.stash)")
        XCTAssertEqual(try contents(fixture, "untracked.txt"), "hook\n")
        XCTAssertEqual(try fixture.git("show", "stash@{0}^3:untracked.txt"), "new")
    }

    func testFastForwardMovesTheBranchThenSwitchesOnce() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", file: "shared.txt", contents: "base\n")
        try fixture.git("branch", "topic")
        let ahead = try fixture.commit("ahead", file: "ahead.txt")
        try fixture.git("switch", "-q", "-c", "work")
        try fixture.write("untracked.txt", "new\n")

        let loaded = try await LoadedRepository(fixture)
        defer { loaded.loader.close() }
        _ = try await loaded.state.repository.fastForward(.localBranch("topic"), to: ahead.revision)
        try await loaded.checkout.run(.localBranch(.localBranch("topic")))

        XCTAssertEqual(try currentBranch(fixture), "topic")
        XCTAssertEqual(try fixture.objectName("HEAD"), ahead)
        XCTAssertEqual(try contents(fixture, "untracked.txt"), "new\n")
        XCTAssertEqual(try fixture.git("stash", "list"), "")
    }
}

@MainActor
private final class LeftInStashSpy: CheckoutDelegate {
    var left: ChangesLeftInStash?
    private(set) var outcomes: [UseCaseOutcome] = []
    func changesLeftInStash(_ left: ChangesLeftInStash) { self.left = left }
    func checkoutDidFail(_ error: Error, fastForwarding branch: Ref, to upstream: Ref) {}
    func checkoutDidFail(_ error: Error) {}
    func useCaseDidFinish(_ outcome: UseCaseOutcome) { outcomes.append(outcome) }
}
