import Foundation
import GitEngine

extension InteractiveRebaseUseCase {
    /// The state an interactive rebase is planned in: the plan from the old base onto the target, the commits as they were, and what each row shows.
    /// git has started the rebase and waits before its first step (`Worktree.beginPlannedRebase`): the list starts as git proposes it with the user's configuration, `fixup!` commits sorted in with `rebase.autoSquash`.
    @MainActor
    package final class Model {
        package let branch: Ref
        /// The commit the steps land on, and how it is named: main or a short SHA.
        package let targetCommit: Commit
        package let namedRef: Ref?
        package let range: RebaseRange
        package let original: [Commit]
        /// The commits of the range that are already in the upstream; nil when there are none.
        package let published: PublishedRewrite?
        /// The target commit that squash-merged the oldest commits of the range, which start as drop.
        package let squashedInto: ObjectName?
        package private(set) var plan: RebasePlan
        package var onChange: (() -> Void)?

        init(branch: Ref, range: RebaseRange, target: Commit, namedRef: Ref?, branches: [ObjectName: [Ref]], published: Int, upstream: String?, planned: PlannedRebase, squashed: Squashed?) {
            self.branch = branch
            self.targetCommit = target
            self.namedRef = namedRef
            self.range = range
            self.original = range.commits
            self.published = PublishedRewrite(published, upstream: upstream)
            squashedInto = squashed?.into
            var plan = RebasePlan(range: range, branches: branches, proposal: planned.proposal)
            for index in plan.steps.indices where plan.steps[index].commit.map({ squashed?.commits.contains($0.id) ?? false }) ?? false {
                plan.steps[index].action = .drop
            }
            // A fixup or squash of a dropped commit has nothing left to fold into, but its change is not in the target: it stays as a commit of its own.
            var hasTarget = false
            for index in plan.steps.indices {
                guard let commit = plan.steps[index].commit else { continue }
                if squashed?.commits.contains(commit.id) ?? false { hasTarget = false; continue }
                if plan.steps[index].action.foldsIntoPrevious, !hasTarget { plan.steps[index].action = .pick }
                if plan.steps[index].action != .drop { hasTarget = true }
            }
            self.plan = plan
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
            guard let group = group(of: index), let head = group.first?.commit else { return }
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

        /// The commits that end up as one with the step at `index`, head first; nil where there is no `groupHead(of:)`.
        package func group(of index: Int) -> [RebaseStep]? {
            guard let head = groupHead(of: index)?.commit else { return nil }
            return plan.groups.first { $0.first?.commit?.id == head.id }
        }

        /// Whether the step at `index` melts into the commit before it, shown below it in the list.
        package func isFolded(_ index: Int) -> Bool {
            plan.steps.indices.contains(index) && plan.steps[index].action.foldsIntoPrevious
        }

        /// The message of the group the step at `index` belongs to, or nil for a dropped step.
        package func message(forGroupOf index: Int) -> String? {
            group(of: index).map { plan.message(of: $0) }
        }

        /// Whether the message of that group can be edited: a reword, or a squash that has to join messages.
        package func isMessageEditable(forGroupOf index: Int) -> Bool {
            group(of: index).map(RebasePlan.hasEditableMessage) ?? false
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

    /// Branches other than the rebased one in the range. While the rebase waits HEAD is detached, so git no longer counts the rebased branch as checked out here.
    static func stackedBranches(in range: RebaseRange, of planned: PlannedRebase, worktree: Worktree) async -> [ObjectName: [Ref]] {
        await worktree.repository.stackedBranches(in: range.commits).compactMapValues { refs in
            let others = refs.filter { $0 != planned.branch }
            return others.isEmpty ? nil : others
        }
    }

    /// The oldest commits of a range that one target commit squash-merged.
    struct Squashed {
        let into: ObjectName
        let commits: Set<ObjectName>
    }
}
