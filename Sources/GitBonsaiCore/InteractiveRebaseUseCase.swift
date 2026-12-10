import Foundation
import GitEngine

/// What the interactive rebase leaves to whoever runs it: the plan it waits for, and how it ended.
@MainActor
package protocol InteractiveRebaseDelegate: ChangesLeftInStashReporting, UseCaseDelegate {
    /// The plan as the user left `question.model`; nil leaves it.
    func interactiveRebasePlan(for question: InteractiveRebaseUseCase.Question) async -> RebasePlan?
    /// The rebase stopped because `command` of its todo list failed; `output` is what git printed.
    func interactiveRebaseDidStop(onFailedCommand command: String, output: String)
    /// The rebase finished without stopping.
    /// The rebase went through; the local changes conflicted on their way back and stay in git's autostash.
    func interactiveRebaseDidFail(_ operation: InteractiveRebaseUseCase.Operation, _ failure: ActionRunner.Failure)
}

/// The interactive rebase of a commit: the plan onto any commit, and its one-step forms (edit message, drop, move up, move down) with their questions. Editing the message hands over to the editor in place.
/// One-step forms are not offered, for the reason a `InteractiveRebaseUseCase.Blocker` names, where git would have to flatten a merge, where there is no parent to start from, and for commits off the current branch's line.
@MainActor
package final class InteractiveRebaseUseCase {
    /// Why a rebase step on a commit is not offered; the app words it.
    package enum Blocker: Equatable {
        /// A merge lies between the commit and HEAD.
        case merge
        /// The repository's first commit has no parent to start from.
        case root
        case nothingAbove
        /// Moving up: the commit is HEAD.
        case topmost
        /// Moving down: the commit below is not in the loaded history.
        case belowNotLoaded
        /// Moving down: only the repository's first commit lies below.
        case onlyRootBelow
        /// The commit is not on the first-parent line of this branch; nil is a detached HEAD.
        case offLine(Ref?)
        case operationInProgress(OperationProgress.Kind)
    }

    package enum RewordAccess: Equatable {
        case allowed
        case disabled(Blocker)
    }

    /// What did not go through: reading the range for the plan, planning a single step, or the rebase itself.
    package enum Operation { case plan, singleStep, rebase }

    package weak var delegate: (any InteractiveRebaseDelegate)?
    private let context: RepositoryContext
    /// From the request until the plan is answered, including the reads before it is asked for, so a second request does not ask a second time.
    private var isPlanning = false
    /// Beyond this many commits below HEAD the history is not walked and no step is offered.
    private static let maximumDistance = 5000

    package init(context: RepositoryContext) {
        self.context = context
    }

    /// Whether the message of `commit` can be edited: nil for commits off the current branch's line, where editing is not offered, otherwise the reason it cannot, or `.allowed`.
    package func rewordAccess(for commit: Commit) -> RewordAccess? {
        guard context.state.currentBranch != nil, context.state.headSHA != nil, let line = firstParentLine(to: commit.id) else { return nil }
        if let kind = context.state.operationProgress?.kind { return .disabled(.operationInProgress(kind)) }
        if commit.parents.isEmpty { return .disabled(.root) }
        return line.contains { $0.parents.count > 1 } ? .disabled(.merge) : .allowed
    }

    /// Why an in-place rebase from `commit`, an ancestor of HEAD, is not offered; nil when it is.
    func inPlaceBlocker(for commit: Commit) -> Blocker? {
        guard firstParentLine(to: commit.id) != nil else { return .offLine(context.state.currentBranch) }
        // Merges are checked when the range is read: one that only brings in what the base has is flattened.
        return commit.id == context.state.headSHA ? .nothingAbove : nil
    }

    /// The one-step forms on a commit, each with what stands in its way.
    package struct Steps {
        package let branch: Ref
        package let moveUp: Blocker?
        package let moveDown: Blocker?
        package let drop: Blocker?
    }

    /// Nil in detached HEAD and before the first commit, where no step is offered.
    package func steps(for commit: Commit) -> Steps? {
        guard let branch = context.state.currentBranch, context.state.headSHA != nil else { return nil }
        let line = firstParentLine(to: commit.id)
        let ownRangeHasMerge = line.map { $0.contains { $0.parents.count > 1 } } ?? false
        let ownStep: Blocker? = line == nil ? .offLine(branch) : commit.parents.isEmpty ? .root : ownRangeHasMerge ? .merge : nil
        let parent = commit.parents.first.flatMap { context.state.history.rowIndex(of: $0) }.map { context.state.history.commits[$0] }
        let below: Blocker? = if let parent { parent.parents.isEmpty ? .onlyRootBelow : parent.parents.count > 1 ? .merge : nil } else { .belowNotLoaded }
        return Steps(branch: branch, moveUp: ownStep ?? (commit.id == context.state.headSHA ? .topmost : nil), moveDown: ownStep ?? below, drop: ownStep)
    }

    /// A branch or tag the current branch could be rebased onto.
    package struct Candidate {
        package let ref: Ref
        /// The worktree that has a local branch checked out.
        package let worktree: Worktree?
        /// The ref's commit; nil while the loaded history does not reach it, and no rebase can be planned.
        package let commit: Commit?
        /// The commit is on the branch's own line: the rebase rewrites in place.
        package let isInPlace: Bool
        package let blocker: Blocker?
    }

    /// Every other local branch, every remote branch and every tag. Empty in detached HEAD.
    package func candidates() -> [Candidate] {
        guard let branch = context.state.currentBranch else { return [] }
        let refs = context.state.snapshot.refs
        let targets = refs.branches.map { ($0.ref, $0.commit) } + refs.remoteTrackingBranches.map { ($0.ref, $0.commit) } + refs.tags.map { ($0.ref, $0.commit) }
        return targets.compactMap { ref, target -> Candidate? in
            guard ref != branch else { return nil }
            let isLocal = ref.kind == .branch
            let worktree = isLocal ? context.state.snapshot.worktreesByBranch[ref] : nil
            guard let row = context.state.history.rowIndex(of: target) else { return Candidate(ref: ref, worktree: worktree, commit: nil, isInPlace: false, blocker: nil) }
            let commit = context.state.history.commits[row]
            let isInPlace = context.state.history.isReachableFromHead(commit.id)
            return Candidate(ref: ref, worktree: worktree, commit: commit, isInPlace: isInPlace, blocker: isInPlace ? inPlaceBlocker(for: commit) : nil)
        }
    }

    /// Asks for the plan of a rebase of the current branch onto a candidate, with the detected base.
    package func planRebase(onto candidate: Candidate) {
        guard let branch = context.state.currentBranch, let commit = candidate.commit else { return finish(.declined) }
        guard !candidate.isInPlace else { return planRebase(branch: branch, onto: commit, namedRef: candidate.ref, detection: .plain(moving: 0)) }
        let worktree = context.worktree
        let targetRef = candidate.ref.kind == .tag ? nil : candidate.ref
        Task {
            let detection = await worktree.repository.detectRebaseBase(of: branch, onto: commit.id, targetRef: targetRef)
            planRebase(branch: branch, onto: commit, namedRef: candidate.ref, detection: detection)
        }
    }

    /// HEAD and its first parents down to `target`, both included; nil when `target` is not on that line within reach of the loaded history.
    /// Without a target the whole line within reach, newest first.
    func firstParentLine(to target: ObjectName?) -> [Commit]? {
        guard var id = context.state.headSHA else { return nil }
        var line: [Commit] = []
        while line.count < Self.maximumDistance, let row = context.state.history.rowIndex(of: id) {
            let commit = context.state.history.commits[row]
            line.append(commit)
            if id == target { return line }
            guard let parent = commit.parents.first else { break }
            id = parent
        }
        return target == nil ? line : nil
    }

    // MARK: Sheet

    /// Asks for the plan of a rebase of `branch` onto `target`: in place on an ancestor of HEAD, otherwise from the detected base, which the plan can change.
    package func planRebase(branch: Ref, onto target: Commit, namedRef: Ref?, detection: RebaseBaseDetection) {
        let repository = context.repository
        let worktree = context.worktree
        let hasLocalChanges = context.state.status?.entries.contains { !$0.isUntracked && !$0.isIgnored } ?? false
        let upstream = context.state.currentUpstream?.shortName
        guard !isPlanning else { return finish(.declined) }
        isPlanning = true
        Task { [self] in
            defer { isPlanning = false }
            do {
                let range = try await worktree.rebaseRange(onto: target.id, detection: detection)
                guard let targetCommit = await worktree.repository.readCommit(target.id.revision) else { throw RebasePlanError.baseNotInHistory }
                let branches = await worktree.repository.stackedBranches(in: range.commits)
                let published = await worktree.publishedCommitCount(rewrittenBy: range.base)
                let model = Model(branch: branch, range: range, target: targetCommit, namedRef: namedRef, branches: branches, published: published, upstream: upstream, hasLocalChanges: hasLocalChanges)
                let suggestions = await Self.suggestions(of: detection, range: range, target: target.id, namedRef: namedRef, in: worktree)
                let refs = (try? await repository.refListing()) ?? RefListing()
                let catalog = RefCatalog(refs: refs, current: suggestions.items, leavingOut: [branch], worktreesByBranch: context.state.snapshot.worktreesByBranch)
                let question = Question(model: model, base: suggestions.initial, catalog: catalog, worktree: worktree, initialNote: Self.note(for: detection, range: range))
                guard let plan = await delegate?.interactiveRebasePlan(for: question) else { return finish(.declined) }
                start(plan, command: Self.command(plan), published: model.published, ended: finish)
            } catch {
                report(error, .plan)
                finish(.failed)
            }
        }
    }

    /// "git rebase -i 1a2b3c4" in place, "git rebase -i --onto 4d5e6f7 1a2b3c4" otherwise.
    package static func command(_ plan: RebasePlan) -> String {
        plan.onto.map { "git rebase -i --onto \($0.short) \(plan.base.short)" } ?? "git rebase -i \(plan.base.short)"
    }

    /// The bases the picker suggests: the detected ones described by why they were found, then the merge base; `initial` is the base the range starts from, listed among them.
    private static func suggestions(of detection: RebaseBaseDetection, range: RebaseRange, target: ObjectName, namedRef: Ref?, in worktree: Worktree) async -> (items: [RefCatalog.Item], initial: RefCatalog.Item) {
        var items: [RefCatalog.Item] = []
        if !range.isInPlace {
            let bases: [RebaseBase] = switch detection {
            case .detected(let base): [base]
            case .tie(let bases): bases
            case .plain: []
            }
            for base in bases {
                if let commit = await worktree.commitSummary(base.commit.revision) { items.append(.commit(commit, note: .leavesOut(base.reason))) }
            }
            if let mergeBase = await worktree.mergeBase(target.revision, .head), !items.contains(where: { $0.revision == mergeBase.revision }), let commit = await worktree.commitSummary(mergeBase.revision) {
                items.append(.commit(commit, note: .mergeBase))
            }
        }
        if let initial = items.first(where: { $0.revision == range.base.revision }) { return (items, initial) }
        let commit = await worktree.commitSummary(range.base.revision) ?? CommitSummary(id: range.base, date: Date(), subject: "")
        let initial = RefCatalog.Item.commit(commit, note: range.isInPlace ? .onTarget(namedRef) : nil)
        return ([initial] + items, initial)
    }

    private static func note(for detection: RebaseBaseDetection, range: RebaseRange) -> BaseNote {
        if range.isInPlace { return .inPlace }
        return switch detection {
        case .detected: .detected
        case .tie: .ambiguous
        case .plain: .plain
        }
    }

    // MARK: Single steps

    package func singleStep(_ step: RebaseSingleStep, _ commit: Commit, branch: Ref) {
        let worktree = context.worktree
        Task { [self] in
            do {
                let plan = try await worktree.singleStepPlan(step, commit: commit.id)
                let hint = await context.state.publishedRewrite(by: plan.base)
                // Dropping and moving run without asking: the status line's Undo resets the branch to ORIG_HEAD.
                start(plan, command: Self.command(plan), published: hint, step: .rebaseStep(step, commit.id), ended: finish)
            } catch {
                report(error, .singleStep)
                finish(.failed)
            }
        }
    }

    // MARK: Running

    /// Runs the plan. An `edit` stop or a conflict is the operation in progress, which says what comes next; a failed command is also reported.
    /// `finished` runs when the rebase went through without stopping and brought the local changes back cleanly. `ended` hears last how it ended: a stop on a failed command as failed, a stop on a conflict or an edit as succeeded, since the operation goes on from there.
    func start(_ plan: RebasePlan, command: String, published: PublishedRewrite?, step: StatusLine.Note? = nil, finished: (@MainActor () -> Void)? = nil, ended: (@MainActor (UseCaseOutcome) -> Void)? = nil) {
        let worktree = context.worktree
        Task { [self] in
            var result = UseCaseOutcome.succeeded
            defer { ended?(result) }
            do {
                let outcome = try await context.write(operation: command) { try await Signposts.measure("rebase.interactive", command) { try await worktree.startInteractiveRebase(plan) } }
                await context.refresh(notes: StatusLine.notes(command: step ?? .command(command), published: published), focus: .followHead)
                switch outcome {
                case .finished:
                    // Carried changes that conflicted on their way back leave conflicts without an operation in progress.
                    if plan.autostash, context.state.status?.conflicted.isEmpty == false {
                        delegate?.changesLeftInStash(await .autostash(in: worktree))
                    } else {
                        finished?()
                    }
                case let .stopped(progress, output):
                    // A conflict or an edit stop is a state of the operation in progress; only a failed command is worth a message.
                    if case let .exec(command)? = progress.stop {
                        delegate?.interactiveRebaseDidStop(onFailedCommand: command, output: output)
                        result = .failed
                    }
                }
            } catch {
                await context.refresh(focus: .followHead)
                report(error, .rebase)
                result = .failed
            }
        }
    }

    private func finish(_ outcome: UseCaseOutcome) {
        delegate?.useCaseDidFinish(outcome)
    }

    private func report(_ error: Error, _ operation: Operation) {
        delegate?.interactiveRebaseDidFail(operation, .failed(error, retryStashed: nil))
    }
}
