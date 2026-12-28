import GitBonsaiTestSupport
import XCTest
@testable import GitEngine

final class InteractiveRebaseTests: XCTestCase {
    /// main: base - a - b - c - d, each commit adding its own file.
    private func linearFixture(name: String = "irebase") throws -> (fixture: FixtureRepo, base: ObjectName) {
        let fixture = try FixtureRepo(name: name)
        let base = try fixture.commit("base", file: "base.txt")
        for name in ["a", "b", "c", "d"] { try fixture.commit(name, file: "\(name).txt") }
        return (fixture, base)
    }

    private func messages(_ fixture: FixtureRepo, _ range: String) throws -> [String] {
        try fixture.git("log", "--reverse", "--format=%B%x1e", range).split(separator: "\u{1e}").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private func subjects(_ fixture: FixtureRepo, _ range: String) throws -> [String] {
        try fixture.git("log", "--reverse", "--format=%s", range).split(separator: "\n").map(String.init)
    }

    private func plan(_ repo: Worktree, base: ObjectName, _ actions: [String: RebaseAction] = [:], order: [String]? = nil) async throws -> RebasePlan {
        let commits = try await repo.rebaseRange(from: base, onto: base).commits
        var plan = RebasePlan(base: base, commits: commits)
        if let order { plan.steps = order.map { subject in plan.steps.first { $0.commit?.subject == subject }! } }
        for index in plan.steps.indices { if let action = actions[plan.steps[index].commit!.subject] { plan.steps[index].action = action } }
        return plan
    }

    private func id(_ plan: RebasePlan, _ subject: String) -> ObjectName {
        plan.steps.first { $0.commit?.subject == subject }!.commit!.id
    }

    // MARK: Todo list

    func testTodoParsingReadsLongAndShortCommandsAndKeepsTheRest() {
        let text = """
        # comment
        pick 1111111 first subject
        r 2222222 # second
        fixup -C 3333333 third
        x make test
        update-ref refs/heads/stacked

        break
        label onto
        """
        XCTAssertEqual(RebaseTodoLine.parseList(text), [
            .commit(.pick, sha: "1111111", subject: "first subject"),
            .commit(.reword, sha: "2222222", subject: "second"),
            .commit(.fixup, sha: "3333333", subject: "third"),
            .exec("make test"),
            .updateRef("refs/heads/stacked"),
            .other(command: "break", argument: ""),
            .other(command: "label", argument: "onto"),
        ])
    }

    func testUpdateRefLinesFollowTheChainThatMeltsIntoTheirCommit() {
        let commits = ["a", "b", "c"].map { Commit(id: ObjectName("sha-\($0)"), parents: [], message: $0) }
        var plan = RebasePlan(base: "base", commits: commits, branches: ["sha-a": ["refs/heads/feature"]])
        plan.steps[1].action = .fixup
        XCTAssertEqual(plan.todoText, "pick sha-a a\nfixup sha-b b\nupdate-ref refs/heads/feature\npick sha-c c\n")
        plan.updateRefs = false
        XCTAssertEqual(plan.todoText, "pick sha-a a\nfixup sha-b b\npick sha-c c\n")
    }

    func testPlanProblemsAndResult() {
        let commits = ["a", "b", "c"].map { Commit(id: ObjectName($0), parents: [], message: "\($0) subject\n\n\($0) body") }
        var plan = RebasePlan(base: "base", commits: commits)
        plan.steps[0].action = .drop
        plan.steps[1].action = .squash
        XCTAssertEqual(plan.problem, .nothingToFoldInto(commits[1]), "after the drop the squash has nothing before it")
        plan.steps[0].action = .pick
        XCTAssertNil(plan.problem)
        XCTAssertEqual(plan.result.map(\.message), ["a subject\n\na body\n\nb subject\n\nb body", "c subject\n\nc body"])
        plan.messages["a"] = "  \n"
        XCTAssertEqual(plan.problem, .emptyMessage(commits[0]))
    }

    // MARK: Running

    /// git's "no" (exit 1) is the only failure that reads as "not an ancestor"; a commit git does not know is an error, not a different rebase plan.
    func testAncestryQuestionThrowsForAnUnknownCommit() async throws {
        let (fixture, base) = try linearFixture(name: "irebase-ancestry")
        defer { fixture.remove() }
        let repo = fixture.worktree
        let side = try fixture.git("commit-tree", "-m", "side", "\(base)^{tree}").trimmingCharacters(in: .whitespacesAndNewlines)

        let baseIsAncestor = try await repo.isAncestorOfHead(base)
        let sideIsAncestor = try await repo.isAncestorOfHead(ObjectName(side))
        XCTAssertTrue(baseIsAncestor)
        XCTAssertFalse(sideIsAncestor)
        do {
            _ = try await repo.isAncestorOfHead(ObjectName(String(repeating: "1", count: 40)))
            XCTFail("an unknown commit must throw")
        } catch is GitError {}
    }

    func testListedOrderIsNewestOnTopAndMovingUpMeansNewer() async throws {
        let (fixture, base) = try linearFixture(name: "irebase-listed")
        defer { fixture.remove() }
        let repo = fixture.worktree
        var plan = try await plan(repo, base: base)
        XCTAssertEqual((0..<4).map { plan.steps[plan.step(atRow: $0)].commit!.subject }, ["d", "c", "b", "a"])

        XCTAssertEqual(plan.moveListed(row: 3, toGap: 0), 0, "a moves to the top")
        XCTAssertEqual(plan.moveListed(row: 1, toGap: 3), 2, "d moves down one row, below c")
        XCTAssertEqual(plan.moveListed(row: 2, toGap: 2), 2, "a gap next to the row leaves it in place")
        XCTAssertTrue(plan.todoText.hasPrefix("pick \(id(plan, "b")) b\npick \(id(plan, "d")) d\npick \(id(plan, "c")) c\npick \(id(plan, "a")) a"), "the todo stays oldest first")

        let outcome = try await repo.startInteractiveRebase(plan)

        guard case .finished = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(try subjects(fixture, "\(base)..main"), ["b", "d", "c", "a"])
    }

    func testReorderRewordSquashAndDropInOneRun() async throws {
        let (fixture, base) = try linearFixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        var plan = try await plan(repo, base: base, ["b": .reword, "a": .squash, "d": .drop], order: ["c", "a", "b", "d"])
        plan.messages[id(plan, "c")] = "c und a zusammen"
        plan.messages[id(plan, "b")] = "b neu formuliert\n\n#42 bleibt als Text"

        let outcome = try await repo.startInteractiveRebase(plan)

        guard case .finished = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(try messages(fixture, "\(base)..main"), ["c und a zusammen", "b neu formuliert\n\n#42 bleibt als Text"])
        XCTAssertEqual(try fixture.git("ls-tree", "--name-only", "HEAD~1"), "a.txt\nbase.txt\nc.txt", "a melted into c")
        XCTAssertFalse(try fixture.git("ls-tree", "--name-only", "HEAD").contains("d.txt"), "d was dropped")
        XCTAssertEqual(try fixture.objectName("HEAD~2"), base)
        let progress = await repo.operationInProgress()
        XCTAssertNil(progress)
    }

    func testSquashWithoutChosenMessageJoinsTheMessagesAndFixupKeepsTheTarget() async throws {
        let (fixture, base) = try linearFixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        let plan = try await plan(repo, base: base, ["b": .squash, "d": .fixup])

        _ = try await repo.startInteractiveRebase(plan)

        XCTAssertEqual(try messages(fixture, "\(base)..main"), ["a\n\nb", "c"])
        XCTAssertEqual(try fixture.git("ls-tree", "--name-only", "HEAD"), "a.txt\nb.txt\nbase.txt\nc.txt\nd.txt")
    }

    func testUnicodeMessagesSurviveRewordAndSquashInAFolderWithSpacesAndQuotes() async throws {
        let (fixture, base) = try linearFixture(name: "it's a täst")
        defer { fixture.remove() }
        let repo = fixture.worktree
        var plan = try await plan(repo, base: base, ["a": .reword, "d": .squash])
        plan.messages[id(plan, "a")] = "Grüße 🌱 – „Zitat“"
        plan.messages[id(plan, "c")] = "Zusammengeführt: 日本語\n\nZweite Zeile ✓"

        _ = try await repo.startInteractiveRebase(plan)

        XCTAssertEqual(try messages(fixture, "\(base)..main"), ["Grüße 🌱 – „Zitat“", "b", "Zusammengeführt: 日本語\n\nZweite Zeile ✓"])
    }

    func testEditStopsThenAmendAndContinueFinish() async throws {
        let (fixture, base) = try linearFixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        let plan = try await plan(repo, base: base, ["b": .edit])
        let b = id(plan, "b")

        let outcome = try await repo.startInteractiveRebase(plan)

        guard case let .stopped(progress, _) = outcome else { return XCTFail("edit stops: \(outcome)") }
        XCTAssertEqual(progress.stop, .edit(commit: b.rawValue, subject: "b"))
        XCTAssertEqual(progress.step, 2)
        XCTAssertEqual(progress.total, 4)
        try fixture.write("b.txt", "b amended\n")
        try fixture.git("add", "b.txt")
        try await repo.commit(message: "b geändert", amend: try fixture.objectName("HEAD"))
        try await repo.continueOperation(.rebase)

        let after = await repo.operationInProgress()
        XCTAssertNil(after)
        XCTAssertEqual(try subjects(fixture, "\(base)..main"), ["a", "b geändert", "c", "d"])
        XCTAssertEqual(try fixture.git("show", "HEAD~2:b.txt"), "b amended")
        let undo = await repo.finishedInteractiveRebase()
        XCTAssertNotNil(undo)
    }

    func testConflictStopsWithTheCommitAndAbortRestoresEverything() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let base = try fixture.commit("base", file: "shared.txt", contents: "one\n")
        try fixture.commit("first", file: "shared.txt", contents: "two\n")
        let second = try fixture.commit("second", file: "shared.txt", contents: "three\n")
        let repo = fixture.worktree
        let plan = try await plan(repo, base: base, order: ["second", "first"])

        let outcome = try await repo.startInteractiveRebase(plan)

        guard case let .stopped(progress, output) = outcome else { return XCTFail("swapping conflicts: \(outcome)") }
        XCTAssertEqual(progress.stop, .conflict(commit: second.rawValue, subject: "second"))
        XCTAssertTrue(output.contains("CONFLICT") || output.contains("could not apply"), output)
        let status = try await repo.status()
        XCTAssertEqual(status.conflicted.map(\.path), ["shared.txt"])

        try await repo.abortOperation(.rebase)
        XCTAssertEqual(try fixture.objectName("HEAD"), second)
        XCTAssertEqual(try fixture.git("status", "--porcelain"), "")
        let session = try await repo.rebaseSession()
        XCTAssertFalse(session.exists, "abort ends the app's session")
    }

    func testRewordOfAConflictingCommitGetsItsMessageWhenContinued() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let base = try fixture.commit("base", file: "shared.txt", contents: "one\n")
        try fixture.commit("first", file: "shared.txt", contents: "two\n")
        try fixture.commit("second", file: "shared.txt", contents: "three\n")
        let repo = fixture.worktree
        var plan = try await plan(repo, base: base, ["second": .reword], order: ["second", "first"])
        plan.messages[id(plan, "second")] = "zweiter, neu"

        _ = try await repo.startInteractiveRebase(plan)
        try fixture.write("shared.txt", "three\n")
        try fixture.git("add", "shared.txt")
        do {
            try await repo.continueOperation(.rebase)
            XCTFail("first conflicts next")
        } catch {}
        try fixture.write("shared.txt", "two\n")
        try fixture.git("add", "shared.txt")
        try await repo.continueOperation(.rebase)

        XCTAssertEqual(try subjects(fixture, "\(base)..main"), ["zweiter, neu", "first"])
    }

    func testFailedExecStopsTheRebase() async throws {
        let (fixture, base) = try linearFixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        var plan = try await plan(repo, base: base)
        plan.steps.insert(RebaseStep(exec: "test -f nothing-here"), at: 2)

        let outcome = try await repo.startInteractiveRebase(plan)

        guard case let .stopped(progress, _) = outcome else { return XCTFail("exec fails: \(outcome)") }
        XCTAssertEqual(progress.stop, .exec("test -f nothing-here"))
        try await repo.skipOperation(.rebase)
        let after = await repo.operationInProgress()
        XCTAssertNil(after)
    }

    func testUpdateRefsMovesAStackedBranchAlong() async throws {
        let (fixture, base) = try linearFixture()
        defer { fixture.remove() }
        try fixture.git("branch", "stacked", "HEAD~2")
        try fixture.git("branch", "elsewhere", "HEAD~1")
        let linked = fixture.url.deletingLastPathComponent().appendingPathComponent("gitbonsai-linked-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: linked) }
        try fixture.git("worktree", "add", "-q", linked, "elsewhere")
        let repo = fixture.worktree
        let commits = try await repo.rebaseRange(from: base, onto: base).commits
        let branches = await repo.repository.stackedBranches(in: commits)
        XCTAssertEqual(branches, [commits[1].id: ["refs/heads/stacked"]], "main is current and elsewhere is checked out in a worktree")
        var plan = RebasePlan(base: base, commits: commits, branches: branches)
        XCTAssertTrue(plan.updateRefs)
        plan.steps[0].action = .reword
        plan.messages[commits[0].id] = "a2"

        _ = try await repo.startInteractiveRebase(plan)

        XCTAssertEqual(try subjects(fixture, "\(base)..stacked"), ["a2", "b"])
        XCTAssertEqual(try fixture.objectName("stacked"), try fixture.objectName("main~2"))

        let finished = await repo.finishedInteractiveRebase()
        let undo = try XCTUnwrap(finished)
        XCTAssertEqual(undo.stacked.map(\.ref), ["refs/heads/stacked"])
        let canUndo = await repo.canUndo(.rebase(undo))
        XCTAssertTrue(canUndo)
        try await repo.undo(.rebase(undo))
        XCTAssertEqual(try subjects(fixture, "\(base)..main"), ["a", "b", "c", "d"])
        XCTAssertEqual(try fixture.objectName("stacked"), commits[1].id, "the stacked branch goes back too")
        let afterUndo = await repo.lastRebaseUndo()
        XCTAssertNil(afterUndo, "an undone rebase offers no second undo")
    }

    /// A stacked branch moved after the rebase stays where it is now; the rest of the rebase is still undone.
    func testUndoLeavesAStackedBranchThatMovedSince() async throws {
        let (fixture, base) = try linearFixture()
        defer { fixture.remove() }
        try fixture.git("branch", "stacked", "HEAD~2")
        let repo = fixture.worktree
        let commits = try await repo.rebaseRange(from: base, onto: base).commits
        var plan = RebasePlan(base: base, commits: commits, branches: await repo.repository.stackedBranches(in: commits))
        plan.steps[0].action = .reword
        plan.messages[commits[0].id] = "a2"
        _ = try await repo.startInteractiveRebase(plan)
        let finished = await repo.finishedInteractiveRebase()
        let undo = try XCTUnwrap(finished)
        try fixture.git("branch", "-f", "stacked", base)

        try await repo.undo(.rebase(undo))

        XCTAssertEqual(try subjects(fixture, "\(base)..main"), ["a", "b", "c", "d"])
        XCTAssertEqual(try fixture.objectName("stacked"), base, "the branch the user moved stays")
    }

    func testUndoIsRefusedOnceHeadHasMoved() async throws {
        let (fixture, base) = try linearFixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        let before = try fixture.objectName("HEAD")
        _ = try await repo.startInteractiveRebase(try await plan(repo, base: base, ["c": .drop]))
        let finished = await repo.finishedInteractiveRebase()
        let undo = try XCTUnwrap(finished)
        XCTAssertEqual(undo.before, before)
        XCTAssertEqual(undo.branch, "refs/heads/main")
        let again = await repo.finishedInteractiveRebase()
        XCTAssertNil(again, "the session ends once it was read")
        let kept = await repo.lastRebaseUndo()
        XCTAssertEqual(kept, undo, "the record stays for a later launch")

        try fixture.commit("later", file: "later.txt")
        let canUndo = await repo.canUndo(.rebase(undo))
        XCTAssertFalse(canUndo)
        let stale = await repo.lastRebaseUndo()
        XCTAssertNil(stale)
        do {
            try await repo.undo(.rebase(undo))
            XCTFail("HEAD moved")
        } catch {}
        XCTAssertEqual(try subjects(fixture, "\(base)..main"), ["a", "b", "d", "later"])
    }

    func testDroppingEverythingResetsToTheBase() async throws {
        let (fixture, base) = try linearFixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        let plan = try await plan(repo, base: base, ["a": .drop, "b": .drop, "c": .drop, "d": .drop])
        XCTAssertTrue(plan.dropsEverything)

        _ = try await repo.startInteractiveRebase(plan)

        XCTAssertEqual(try fixture.objectName("main"), base)
    }

    func testMergesInTheRangeAndBasesOutsideHistoryAreRefused() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        let base = try fixture.commit("base", file: "base.txt")
        try fixture.git("switch", "-q", "-c", "side")
        try fixture.commit("side", file: "side.txt")
        try fixture.git("switch", "-q", "main")
        try fixture.commit("main", file: "main.txt")
        try fixture.git("merge", "-q", "--no-edit", "side")
        let side = try fixture.objectName("side")
        let repo = fixture.worktree

        do {
            _ = try await repo.rebaseRange(from: base, onto: base).commits
            XCTFail("the merge brings in a commit the base does not have")
        } catch let error as RebasePlanError {
            guard case let .mergeInRange(broughtIn) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(broughtIn.map(\.id), [side])
            XCTAssertEqual(broughtIn.map(\.message), ["side"])
        }
        try fixture.git("switch", "-q", "-c", "other", base)
        try fixture.commit("other", file: "other.txt")
        do {
            _ = try await repo.rebaseRange(from: side, onto: side).commits
            XCTFail("side is not in other's history")
        } catch let error as RebasePlanError {
            XCTAssertEqual(error, .baseNotInHistory)
        }
    }

    /// The branch pulled the target in earlier: the merge brings nothing the target lacks, so flattening it loses nothing.
    func testMergeOfTheTargetItselfIsFlattened() async throws {
        let fixture = try FixtureRepo()
        defer { fixture.remove() }
        try fixture.commit("base", file: "base.txt")
        try fixture.git("switch", "-q", "-c", "feature")
        try fixture.commit("f1", file: "f1.txt")
        try fixture.git("switch", "-q", "main")
        let main = try fixture.commit("m1", file: "m1.txt")
        try fixture.git("switch", "-q", "feature")
        try fixture.git("merge", "-q", "--no-edit", "main")
        try fixture.commit("f2", file: "f2.txt")
        let repo = fixture.worktree

        let range = try await repo.rebaseRange(from: main, onto: main)
        XCTAssertEqual(range.commits.map(\.subject), ["f1", "f2"])
        XCTAssertEqual(range.flattenedMerges, 1)
        let outcome = try await repo.startInteractiveRebase(RebasePlan(range: range))

        guard case .finished = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(try subjects(fixture, "main..feature"), ["f1", "f2"])
        XCTAssertEqual(try fixture.git("rev-list", "--merges", "--count", "main..feature"), "0")
    }

    func testDirtyWorkingTreeNeedsAutostash() async throws {
        let (fixture, base) = try linearFixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        try fixture.write("a.txt", "local change\n")
        var plan = try await plan(repo, base: base, ["d": .drop])

        do {
            _ = try await repo.startInteractiveRebase(plan)
            XCTFail("git refuses a dirty tree without autostash")
        } catch is GitError {}
        let session = try await repo.rebaseSession()
        XCTAssertFalse(session.exists, "a refused start leaves no session behind")

        plan.autostash = true
        _ = try await repo.startInteractiveRebase(plan)
        XCTAssertEqual(try subjects(fixture, "\(base)..main"), ["a", "b", "c"])
        XCTAssertEqual(try String(contentsOf: fixture.url.appendingPathComponent("a.txt"), encoding: .utf8), "local change\n")
    }

    // MARK: Single steps

    func testSingleStepRewordAndDrop() async throws {
        let (fixture, base) = try linearFixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        let b = try fixture.objectName("HEAD~2")

        let reword = try await repo.singleStepPlan(.reword("b – neu"), commit: b)
        XCTAssertEqual(reword.steps.map(\.action), [.reword, .pick, .pick], "the range starts right below b")
        _ = try await repo.startInteractiveRebase(reword)
        XCTAssertEqual(try subjects(fixture, "\(base)..main"), ["a", "b – neu", "c", "d"])

        let c = try fixture.objectName("HEAD~1")
        _ = try await repo.startInteractiveRebase(try await repo.singleStepPlan(.drop, commit: c))
        XCTAssertEqual(try subjects(fixture, "\(base)..main"), ["a", "b – neu", "d"])
    }

    func testSingleStepMovesSwapWithTheNeighbour() async throws {
        let (fixture, base) = try linearFixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        let b = try fixture.objectName("HEAD~2")

        _ = try await repo.startInteractiveRebase(try await repo.singleStepPlan(.moveUp, commit: b))
        XCTAssertEqual(try subjects(fixture, "\(base)..main"), ["a", "c", "b", "d"])

        let d = try fixture.objectName("HEAD")
        _ = try await repo.startInteractiveRebase(try await repo.singleStepPlan(.moveDown, commit: d))
        XCTAssertEqual(try subjects(fixture, "\(base)..main"), ["a", "c", "d", "b"])
    }

    func testSingleStepsRefuseRootHeadAndForeignCommits() async throws {
        let (fixture, base) = try linearFixture()
        defer { fixture.remove() }
        let repo = fixture.worktree
        let a = try fixture.objectName("HEAD~3")
        let head = try fixture.objectName("HEAD")
        try fixture.git("switch", "-q", "-c", "side", a)
        let foreign = try fixture.commit("side", file: "side.txt")
        try fixture.git("switch", "-q", "main")

        let cases: [(RebaseSingleStep, ObjectName, RebasePlanError)] = [
            (.drop, base, .rootCommit),
            (.moveDown, a, .rootCommit),
            (.moveUp, head, .nothingAbove),
            (.drop, foreign, .notOnCurrentBranch),
        ]
        for (step, commit, expected) in cases {
            do {
                _ = try await repo.singleStepPlan(step, commit: commit)
                XCTFail("\(step) on \(commit.short) should be refused")
            } catch let error as RebasePlanError {
                XCTAssertEqual(error, expected, "\(step)")
            }
        }
    }

    // MARK: Planned rebase

    /// main: base - A - B - fixup! A (lower) - C - amend! C, with a local change.
    private func autosquashFixture() throws -> (fixture: FixtureRepo, base: ObjectName) {
        let fixture = try FixtureRepo(name: "irebase-planned")
        let base = try fixture.commit("base", file: "base.txt")
        try fixture.commit("A", file: "a.txt")
        try fixture.commit("B", file: "b.txt")
        try fixture.commit("fixup! A", file: "a.txt", contents: "fixed\n")
        try fixture.git("branch", "lower")
        try fixture.commit("C", file: "c.txt")
        try fixture.commit("amend! C\n\nC better", file: "c.txt", contents: "amended\n")
        try fixture.write("base.txt", "local\n")
        return (fixture, base)
    }

    func testPlannedRebaseWaitsWithGitsOwnListAndCancelRestoresEverything() async throws {
        let (fixture, base) = try autosquashFixture()
        defer { fixture.remove() }
        try fixture.git("config", "rebase.autoSquash", "true")
        let head = try fixture.objectName("HEAD")
        let repo = fixture.worktree

        let planned = try await repo.beginPlannedRebase(from: base, onto: base, targetRef: nil)

        XCTAssertEqual(planned.originalHead, head)
        XCTAssertEqual(planned.branch, "refs/heads/main")
        XCTAssertEqual(RebaseTodoLine.parseList(planned.proposal).compactMap { if case let .commit(action, _, subject) = $0 { "\(action.rawValue) \(subject)" } else { nil } }, ["pick A", "fixup fixup! A", "pick B", "pick C", "fixup amend! C"])
        XCTAssertTrue(planned.proposal.contains("fixup -C "), "git's own amend! handling")
        let progress = await repo.operationInProgress()
        XCTAssertEqual(progress?.stop, .planning)
        XCTAssertEqual(try fixture.git("status", "--porcelain", "--untracked-files=no"), "", "git stashed the local change when it started")
        let found = await repo.plannedRebase()
        XCTAssertEqual(found, planned, "found again as after a restart")

        try await repo.cancelPlannedRebase()

        XCTAssertEqual(try fixture.objectName("HEAD"), head)
        XCTAssertEqual(try fixture.git("symbolic-ref", "HEAD"), "refs/heads/main")
        XCTAssertEqual(try fixture.git("status", "--porcelain", "--untracked-files=no"), " M base.txt")
        let after = await repo.operationInProgress()
        XCTAssertNil(after)
    }

    func testPlanFromGitsProposalKeepsItsOrderAndShowsLeftOutCommitsAsDrops() {
        let commits = ["a1", "b2", "c3", "d4"].map { Commit(id: ObjectName($0 + String(repeating: "0", count: 38)), parents: [], message: $0 == "d4" ? "amend! a\n\nbetter a" : $0) }
        let range = RebaseRange(base: "base", target: "target", commits: commits, alreadyOnTarget: [commits[1].id])
        let proposal = "pick a1 # a\nfixup -C d4 # amend! a\nupdate-ref refs/heads/stacked\npick c3 # c\n\n# Rebase …\n"
        let plan = RebasePlan(range: range, branches: [commits[2].id: ["refs/heads/stacked"]], proposal: proposal)
        XCTAssertEqual(plan.steps.map { "\($0.action.rawValue) \($0.commit!.id.rawValue.prefix(2))" }, ["reword a1", "fixup d4", "drop b2", "pick c3"])
        XCTAssertEqual(plan.messages[commits[0].id], "better a")
        XCTAssertTrue(plan.updateRefs)
        XCTAssertEqual(plan.onto, "target")
    }

    /// A lower branch ends in a `fixup!` commit: started with git's autosquashed list, it ends at the commit the fixup melted into.
    func testPlannedRebaseRunsTheListAndMovesALowerBranchWithItsFixup() async throws {
        let (fixture, base) = try autosquashFixture()
        defer { fixture.remove() }
        try fixture.git("config", "rebase.autoSquash", "true")
        try fixture.git("config", "rebase.updateRefs", "true")
        let repo = fixture.worktree
        let range = try await repo.rebaseRange(from: base, onto: base)
        let planned = try await repo.beginPlannedRebase(from: base, onto: base, targetRef: nil)
        let plan = RebasePlan(range: range, branches: await repo.repository.stackedBranches(in: range.commits).filter { !$0.value.contains("refs/heads/main") }, proposal: planned.proposal)
        XCTAssertTrue(plan.updateRefs)

        let outcome = try await repo.continuePlannedRebase(plan)

        guard case .finished = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(try subjects(fixture, "\(base)..main"), ["A", "B", "C better"])
        XCTAssertEqual(try subjects(fixture, "\(base)..lower"), ["A"])
        XCTAssertEqual(try fixture.git("show", "main~2:a.txt"), "fixed")
        XCTAssertEqual(try fixture.git("show", "main:c.txt"), "amended")
        XCTAssertEqual(try fixture.git("status", "--porcelain", "--untracked-files=no"), " M base.txt")
        let undo = await repo.finishedInteractiveRebase()
        XCTAssertEqual(undo?.stacked.map(\.ref), ["refs/heads/lower"])
    }
}
