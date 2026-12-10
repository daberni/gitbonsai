import Foundation
import GitBonsaiCore
import GitEngine
import System

extension BranchWorktreeSheet {
    enum Request {
        case createBranch(name: String, start: Revision, checkout: Bool)
        case createWorktree(path: FilePath, target: CreateWorktreeUseCase.Target)
    }

    typealias Submit = @MainActor (Request) async throws -> Void

    struct Question {
        enum Purpose { case branch, worktree }

        let worktree: Worktree
        let purpose: Purpose
        let checkoutBlocker: CommandRules.Blocker?
        let existingBranches: Set<String>
        let catalog: RefCatalog
        let selection: RefCatalog.Item?
        let suggestedName: String?

        @MainActor
        static func read(for purpose: Purpose, start: CreationStart?, state: RepositoryState) async -> Self {
            let worktree = state.worktree
            let snapshot = state.snapshot
            let checkoutBlocker = CommandRules.movingHead(operation: state.operationProgress?.kind)
            let refs = (try? await worktree.repository.refListing()) ?? RefListing()
            var current: [RefCatalog.Item] = []
            if let head = await worktree.currentHead(), let id = head.commit, let summary = await worktree.commitSummary(id.revision) {
                current.append(.head(branch: head.branch, commit: summary))
            }

            if case .commit(let commit) = start {
                current.append(.commit(CommitSummary(id: commit.id, date: commit.committerDate, subject: commit.subject)))
            }
            let catalog = RefCatalog(refs: refs, current: current, worktreesByBranch: snapshot.worktreesByBranch)
            let selection: RefCatalog.Item? = switch start {
            case .ref(let ref): catalog.item(for: ref)
            case .commit: current.last
            case nil: current.first
            }
            let existing = Set(refs.branches.map(\.name))
            var suggestedName: String?
            if purpose == .worktree, let remote = selection?.ref.flatMap(refs.remoteTrackingBranch) {
                let branch = remote.branchOnRemote
                if let name = branch.branchName, !existing.contains(where: { $0 == name || $0.hasPrefix(name + "/") || name.hasPrefix($0 + "/") }), await worktree.repository.isValidBranchName(branch) {
                    suggestedName = name
                }
            }
            return Self(worktree: worktree, purpose: purpose, checkoutBlocker: checkoutBlocker, existingBranches: existing, catalog: catalog, selection: selection, suggestedName: suggestedName)
        }

        func defaultPath(for name: String) -> FilePath { worktree.repository.mainWorktreePath.suffixed(name) }

        enum NameCheck { case valid, exists, invalid }

        func checkName(_ name: String) async -> NameCheck {
            if existingBranches.contains(name) { return .exists }
            return await worktree.repository.isValidBranchName(.localBranch(name)) ? .valid : .invalid
        }

        func reusedBranch(name: String, selection: RefCatalog.Item?) -> String? {
            guard purpose == .worktree, name.isEmpty, let selection, case .localBranch(isHead: false, worktree: nil) = selection.kind else { return nil }
            return selection.ref?.branchName
        }

        func request(name: String, selection: RefCatalog.Item, checkout: Bool, worktreePath: FilePath?) -> Request {
            let start = selection.ref?.revision ?? selection.revision
            guard let worktreePath else { return .createBranch(name: name, start: start, checkout: checkout) }
            let target: CreateWorktreeUseCase.Target
            if let branch = reusedBranch(name: name, selection: selection) {
                target = .existingBranch(.localBranch(branch))
            } else if purpose == .worktree, name.isEmpty {
                target = .detached(start)
            } else {
                target = .newBranch(name: name, start: start)
            }
            return .createWorktree(path: worktreePath, target: target)
        }
    }
}
