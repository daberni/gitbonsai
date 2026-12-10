import Foundation
import GitEngine

extension InteractiveRebaseUseCase {
    /// The state an interactive rebase is planned in: the plan from the old base onto the target, the commits as they were, and what each row shows.
    /// The old base can change while it is planned; the list then starts over with the new range.
    @MainActor
    package final class Model {
        package let branch: Ref
        /// The commit the steps land on, and how it is named: main or a short SHA.
        package let targetCommit: Commit
        package let namedRef: Ref?
        package let hasLocalChanges: Bool
        package private(set) var range: RebaseRange
        package private(set) var original: [Commit]
        /// The commits of the range that are already in the upstream; nil when there are none.
        package private(set) var published: PublishedRewrite?
        private let upstream: String?
        package private(set) var plan: RebasePlan
        package var onChange: (() -> Void)?
        /// The range was replaced: the rows are new.
        package var onReload: (() -> Void)?

        init(branch: Ref, range: RebaseRange, target: Commit, namedRef: Ref?, branches: [ObjectName: [Ref]], published: Int, upstream: String?, hasLocalChanges: Bool) {
            self.branch = branch
            self.targetCommit = target
            self.namedRef = namedRef
            self.hasLocalChanges = hasLocalChanges
            self.range = range
            self.original = range.commits
            self.upstream = upstream
            self.published = PublishedRewrite(published, upstream: upstream)
            var plan = RebasePlan(range: range, branches: branches)
            plan.autostash = hasLocalChanges
            self.plan = plan
        }

        /// Loads another old base and applies it only while its selection task is still current.
        package func changeBase(to revision: Revision, in worktree: Worktree) async -> BaseChange {
            do {
                try Task.checkCancellation()
                guard let base = await worktree.repository.readCommit(revision) else {
                    try Task.checkCancellation()
                    return .notACommit(revision)
                }
                let range = try await worktree.rebaseRange(from: base.id, onto: targetCommit.id)
                let branches = await worktree.repository.stackedBranches(in: range.commits)
                let published = await worktree.publishedCommitCount(rewrittenBy: range.base)
                try Task.checkCancellation()
                replace(range: range, branches: branches, published: published)
                return .applied(inPlace: range.isInPlace)
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failed(error)
            }
        }

        private func replace(range: RebaseRange, branches: [ObjectName: [Ref]], published: Int) {
            var plan = RebasePlan(range: range, branches: branches)
            plan.autostash = self.plan.autostash
            if !branches.isEmpty, !self.plan.branches.isEmpty { plan.updateRefs = self.plan.updateRefs }
            self.range = range
            self.original = range.commits
            self.published = PublishedRewrite(published, upstream: upstream)
            self.plan = plan
            onReload?()
            changed()
        }

        package func isAlreadyOnTarget(_ index: Int) -> Bool {
            plan.steps[index].commit.map { range.alreadyOnTarget.contains($0.id) } ?? false
        }

        /// A rebase onto another commit rewrites the branch even with an unchanged list.
        package var canStart: Bool { plan.problem == nil && (plan.movesBase || !isUnchanged) }

        package var steps: [RebaseStep] { plan.steps }

        // MARK: Editing

        package func setAction(_ action: RebaseAction, at index: Int) {
            guard plan.steps.indices.contains(index), plan.steps[index].action != action else { return }
            plan.steps[index].action = action
            changed()
        }

        /// Moves the step shown in `row` into the gap before row `gap`, newest on top. Returns the row it lands in.
        @discardableResult
        package func moveListed(row: Int, toGap gap: Int) -> Int {
            let landed = plan.moveListed(row: row, toGap: gap)
            if landed != row { changed() }
            return landed
        }

        /// The message of the commit the step at `index` ends up in; a message equal to git's own proposal is not stored.
        package func setMessage(_ message: String, forGroupOf index: Int) {
            guard let head = groupHead(of: index)?.commit else { return }
            let group = plan.groups.first { $0.first?.commit?.id == head.id } ?? []
            let proposal = RebasePlan.defaultMessage(of: group)
            let stored = message == proposal ? nil : message
            guard plan.messages[head.id] != stored else { return }
            plan.messages[head.id] = stored
            changed()
        }

        /// Replaces the first line of the group's message, as the subject field of a reword row does.
        package func setSubject(_ subject: String, at index: Int) {
            let current = message(forGroupOf: index) ?? ""
            let rest = current.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first.map { "\n" + $0 } ?? ""
            setMessage(subject + rest, forGroupOf: index)
        }

        package func setUpdateRefs(_ on: Bool) {
            plan.updateRefs = on
            changed()
        }

        package func setAutostash(_ on: Bool) {
            plan.autostash = on
            changed()
        }

        private func changed() { onChange?() }

        // MARK: Reading

        /// The step that keeps its place for the step at `index`: itself, or the commit a squash or fixup melts into. Nil for a dropped step and a fold with nothing before it.
        package func groupHead(of index: Int) -> RebaseStep? {
            guard plan.steps.indices.contains(index), plan.steps[index].action != .drop else { return nil }
            var position = index
            while position >= 0 {
                let step = plan.steps[position]
                if step.commit != nil, step.action != .drop, !step.action.foldsIntoPrevious { return step }
                position -= 1
            }
            return nil
        }

        /// Whether the step at `index` melts into the commit before it, shown below it in the list.
        package func isFolded(_ index: Int) -> Bool {
            plan.steps.indices.contains(index) && plan.steps[index].action.foldsIntoPrevious
        }

        /// The message of the group the step at `index` belongs to, or nil for a dropped step.
        package func message(forGroupOf index: Int) -> String? {
            guard let head = groupHead(of: index)?.commit, let group = plan.groups.first(where: { $0.first?.commit?.id == head.id }) else { return nil }
            return plan.message(of: group)
        }

        /// Whether the message of that group can be edited: a reword, or a squash that has to join messages.
        package func isMessageEditable(forGroupOf index: Int) -> Bool {
            guard let head = groupHead(of: index)?.commit, let group = plan.groups.first(where: { $0.first?.commit?.id == head.id }) else { return false }
            return RebasePlan.hasEditableMessage(group)
        }

        /// The subject a row shows: for a reword the one it will get.
        package func subject(at index: Int) -> String {
            let step = plan.steps[index]
            if step.action == .reword, let message = message(forGroupOf: index) {
                return message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            }
            return step.commit?.subject ?? step.command ?? ""
        }

        /// Branches other than the current one at the step's commit, without `refs/heads/`.
        package func branches(at index: Int) -> [String] {
            guard let id = plan.steps[index].commit?.id else { return [] }
            return (plan.branches[id] ?? []).map(\.shortName)
        }

        package var isUnchanged: Bool { plan.isUnchanged(from: original) }
    }

    package enum BaseChange {
        case applied(inPlace: Bool)
        case notACommit(Revision)
        case failed(Error)
        case cancelled
    }

    /// How the old base of an interactive rebase was found; the app words it.
    package enum BaseNote: Equatable {
        /// The commits stay on their base and only the list is edited.
        case inPlace
        case detected
        /// Several bases fit equally well.
        case ambiguous
        /// The merge base, nothing better detected.
        case plain
    }

    /// What planning an interactive rebase edits and offers: the plan as `model`, the old bases to pick from and what each choice loads.
    @MainActor
    package struct Question {
        package let model: Model
        /// The old base chosen first; `catalog` lists it with the other candidates under its current section.
        package let base: RefCatalog.Item
        package let catalog: RefCatalog
        /// The worktree whose history the base picker reads.
        package let worktree: Worktree
        /// Says how the old base was found, next to the picker.
        package let initialNote: BaseNote
    }
}
