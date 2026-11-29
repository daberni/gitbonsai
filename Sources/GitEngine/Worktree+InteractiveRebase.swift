import Foundation

/// Why the app refuses to plan or start an interactive rebase.
public enum RebasePlanError: Error, Sendable, Equatable {
    /// The base is not an ancestor of HEAD.
    case baseNotInHistory
    /// A merge between the base and HEAD brings in these commits, which the base does not have; flattening it would replay or lose them.
    case mergeInRange(bringsIn: [Commit])
    /// The base is HEAD itself.
    case nothingToRebase
    /// The commit is not on the current branch's own line of commits.
    case notOnCurrentBranch
    /// The root commit has no parent to start from.
    case rootCommit
    /// HEAD has no commit above it to swap with.
    case nothingAbove
    /// A squash needs at least two commits.
    case tooFewCommits
    /// The commits to squash have others between them.
    case notConsecutive
    /// A merge lies among or above the commits to squash.
    case containsMerge
    /// The first commit that stays squashes or fixes up, and there is nothing before it to fold into.
    case nothingToFoldInto(Commit)
    /// A reword or a squash would leave the commit without a message.
    case emptyMessage(Commit)
}

/// How a started interactive rebase ended for now.
public enum InteractiveRebaseOutcome: Sendable, Equatable {
    /// `firstCommit` is the commit the plan's first step became, such as a reworded commit; nil when that step was dropped or git left out commits it found already applied.
    case finished(firstCommit: ObjectName?)
    /// git stopped at an `edit`, a conflict or a failed `exec`; `output` is what git said.
    case stopped(OperationProgress, output: String)
}

/// The context menu's one-step forms of an interactive rebase.
public enum RebaseSingleStep: Sendable, Equatable {
    case reword(String)
    case drop
    /// Swaps the commit with the one above it, its child.
    case moveUp
    /// Swaps the commit with the one below it, its parent.
    case moveDown
}

extension RebasePlan {
    /// The plan touches HEAD and nothing else: no commit above it and no other branch that would have to move along.
    public var rewordsHeadAlone: Bool { onto == nil && steps.count == 1 && branches.isEmpty }
}

extension Worktree {
    /// The commits `base..HEAD`, oldest first, which an interactive rebase from `base` replays. Refuses a base outside HEAD's history and a range with merges that bring in commits the base lacks.
    public func rebaseCommits(after base: ObjectName) async throws -> [Commit] {
        try await inPlaceRange(after: base).commits
    }

    /// The first-parent line `base..HEAD` without its merges, and how many merges it drops. A merge whose other parents only bring in what `base` already has (the target pulled in earlier) is flattened like `git rebase -i` does; any other merge is refused with the commits it brings in.
    private func inPlaceRange(after base: ObjectName) async throws -> (commits: [Commit], merges: Int) {
        guard try await isAncestor(base.revision, of: .head) else { throw RebasePlanError.baseNotInHistory }
        let format = LogFormat.formatArgument
        let line = LogParser.parse(try await runner.run(["log", "--reverse", "--first-parent", format, "\(base)..HEAD"]).stdout)
        let merges = line.filter { $0.parents.count > 1 }
        if !merges.isEmpty {
            // Commits of the range off the first-parent line came in through a merge and are not in the base.
            let all = LogParser.parse(try await runner.run(["log", "--reverse", "--topo-order", "--no-merges", format, "\(base)..HEAD"]).stdout)
            let onLine = Set(line.map(\.id))
            let broughtIn = all.filter { !onLine.contains($0.id) }
            if !broughtIn.isEmpty { throw RebasePlanError.mergeInRange(bringsIn: broughtIn) }
        }
        let commits = line.filter { $0.parents.count <= 1 }
        if commits.isEmpty { throw RebasePlanError.nothingToRebase }
        return (commits, merges.count)
    }

    /// The commits an interactive rebase of the current branch onto `target` replays, from `base` on. With `base == target` it is the in-place rebase of `rebaseCommits(after:)`;
    /// otherwise `base` need not be an ancestor of HEAD (a branch whose commits stay behind, say), merges are flattened, and commits whose changes the target already has are marked by `git cherry`.
    public func rebaseRange(from base: ObjectName, onto target: ObjectName) async throws -> RebaseRange {
        guard base != target else {
            let range = try await inPlaceRange(after: base)
            return RebaseRange(base: base, target: target, commits: range.commits, alreadyOnTarget: [], flattenedMerges: range.merges)
        }
        // Like a plain `git rebase` without --rebase-merges, merges in the range are flattened: only their commits are replayed, in topological order.
        let result = try await runner.run(["log", "--reverse", "--topo-order", "--no-merges", LogFormat.formatArgument, "\(base)..HEAD"])
        let commits = LogParser.parse(result.stdout)
        if commits.isEmpty { throw RebasePlanError.nothingToRebase }
        let merges = try Self.count(in: try await runner.run(["rev-list", "--count", "--merges", "\(base)..HEAD"]))
        // `git cherry <upstream> <head> <limit>` marks with "-" each commit of limit..head whose patch-id the upstream has.
        let cherry = try await runner.run(["cherry", target.rawValue, "HEAD", base.rawValue]).stdoutString
        let applied = Set(cherry.split(separator: "\n").filter { $0.hasPrefix("- ") }.map { ObjectName(String($0.dropFirst(2))) })
        return RebaseRange(base: base, target: target, commits: commits, alreadyOnTarget: applied, flattenedMerges: merges)
    }


    /// Whether `commit` is HEAD or one of its ancestors, which makes a rebase onto it an in-place rebase.
    public func isAncestorOfHead(_ commit: ObjectName) async throws -> Bool {
        try await isAncestor(commit.revision, of: .head)
    }


    /// What a rebase of the current branch onto `target` replays. A target in HEAD's history is the in-place rebase from there; otherwise the range starts at the detected base,
    /// the first of tied candidates, or the merge base when nothing better was found.
    public func rebaseRange(onto target: ObjectName, detection: RebaseBaseDetection) async throws -> RebaseRange {
        if try await isAncestorOfHead(target) { return try await rebaseRange(from: target, onto: target) }
        let detected: ObjectName? = switch detection {
        case .detected(let base): base.commit
        case .tie(let bases): bases.first?.commit
        case .plain: nil
        }
        let mergeBase = await mergeBase(target.revision, .head)
        guard let base = detected ?? mergeBase else { throw RebasePlanError.baseNotInHistory }
        return try await rebaseRange(from: base, onto: target)
    }


    /// The plan of a one-step change: the range starts right below the commits it touches, so nothing else is rewritten more than needed. Stacked branches move along.
    public func singleStepPlan(_ step: RebaseSingleStep, commit: ObjectName) async throws -> RebasePlan {
        let below: Revision = step == .moveDown ? "\(commit)^^" : "\(commit)^"
        guard let base = try await existingCommit(below) else {
            throw try await existingCommit(commit.revision) == nil ? RebasePlanError.notOnCurrentBranch : RebasePlanError.rootCommit
        }
        let commits: [Commit]
        do {
            commits = try await rebaseCommits(after: base)
        } catch RebasePlanError.baseNotInHistory {
            throw RebasePlanError.notOnCurrentBranch
        }
        let position = step == .moveDown ? 1 : 0
        guard commits.indices.contains(position), commits[position].id == commit else { throw RebasePlanError.notOnCurrentBranch }
        var plan = RebasePlan(base: base, commits: commits, branches: await repository.stackedBranches(in: commits))
        switch step {
        case let .reword(message):
            plan.steps[0].action = .reword
            plan.messages[commit] = message
        case .drop:
            plan.steps[0].action = .drop
        case .moveUp:
            guard commits.count > 1 else { throw RebasePlanError.nothingAbove }
            plan.steps.swapAt(0, 1)
        case .moveDown:
            plan.steps.swapAt(0, 1)
        }
        return plan
    }

    /// Gives the commit a plan of `singleStepPlan(.reword(_:), commit:)` starts with the new `message`.
    /// HEAD alone is amended with `git commit --amend --only`, which leaves the index out, so staged changes stay staged and outside the commit; it can be undone like a rebase.
    /// Everything else runs the plan; uncommitted changes are stashed for it and brought back with their staged state when `plan.autostash` is on.
    public func reword(_ plan: RebasePlan, message: String) async throws -> InteractiveRebaseOutcome {
        guard let commit = plan.steps.first?.commit else { throw RebasePlanError.nothingToRebase }
        if plan.rewordsHeadAlone, await operationInProgress() == nil {
            return .finished(firstCommit: try await amendHeadMessage(message))
        }
        var plan = plan
        plan.steps[0].action = .reword
        plan.messages[commit.id] = message
        return try await startInteractiveRebase(plan)
    }

    /// Rewrites only HEAD's message and leaves `ORIG_HEAD` and an undo record as a finished rebase does; returns the new HEAD.
    private func amendHeadMessage(_ message: String) async throws -> ObjectName {
        let before = try await commit(of: .head)
        let branch = await currentHead()?.branch
        _ = try await runner.runWrite(["commit", "--amend", "--only", "--cleanup=whitespace", "-F", "-"], stdin: Data(message.utf8))
        let after = try await commit(of: .head)
        _ = try await runner.runWrite(["update-ref", "ORIG_HEAD", before.rawValue])
        try await rebaseSession().finish(with: RebaseUndo(branch: branch, before: before, after: after, stacked: []))
        return after
    }

    /// Runs `git rebase --interactive` with the todo list and messages of `plan`. git stopping at an `edit`, a conflict or a failed `exec` is no error: the rebase stays in progress and the banner takes over.
    public func startInteractiveRebase(_ plan: RebasePlan) async throws -> InteractiveRebaseOutcome {
        if let problem = plan.problem { throw problem }
        let head = try await commit(of: .head)
        let branch = await currentHead()?.branch
        let stacked = plan.updateRefs ? plan.branches.flatMap { sha, refs in refs.map { RebaseUndo.Move(ref: $0, before: sha, after: nil) } }.sorted { $0.ref < $1.ref } : []
        let session = try await rebaseSession()
        try session.create(for: plan, state: RebaseUndo(branch: branch, before: head, after: nil, stacked: stacked))
        let arguments = Self.messageConfig + [
            "rebase", "--interactive", "--no-autosquash", "--empty=drop",
            plan.updateRefs ? "--update-refs" : "--no-update-refs",
            plan.autostash ? "--autostash" : "--no-autostash",
        ] + (plan.onto.map { ["--onto", $0.rawValue] } ?? []) + [
            "--end-of-options", plan.base.rawValue,
        ]
        do {
            let result = try await runner.runWrite(arguments, environment: session.environment)
            if let progress = await operationInProgress() { return .stopped(progress, output: result.stderr + result.stdoutString) }
            return .finished(firstCommit: await landing(of: plan))
        } catch let error as GitError {
            if let progress = await operationInProgress() { return .stopped(progress, output: error.stderr) }
            session.remove()
            throw error
        }
    }

    /// Where the plan's first commit landed. The new commits sit on HEAD's first-parent line in the plan's order, unless git left out some it found already applied; then the place is unknown.
    private func landing(of plan: RebasePlan) async -> ObjectName? {
        let result = plan.result
        guard let first = result.first, first.head.id == plan.steps.first?.commit?.id else { return nil }
        guard (try? await countCommits(from: (plan.onto ?? plan.base).revision, to: .head)) == result.count else { return nil }
        return try? await commit(of: result.count == 1 ? .head : "HEAD~\(result.count - 1)")
    }

    /// Messages the app prepared are taken as they are: lines starting with `#` stay, as in the commit form.
    static let messageConfig = ["-c", "commit.cleanup=whitespace"]
}
