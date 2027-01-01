import Foundation

extension Repository {
    /// Whether git accepts `branch` as a new local branch. `check-ref-format --branch` also expands shorthands such as `@{-1}`; only a name it returns unchanged counts.
    public func isValidBranchName(_ branch: Ref) async -> Bool {
        let name = branch.shortName
        guard !name.isEmpty, let result = try? await runner.run(["check-ref-format", "--branch", name]) else { return false }
        return result.stdoutString.trimmingCharacters(in: .newlines) == name
    }

    /// Creates local branch `branch` at `revision` without checking it out. Fails when the branch exists.
    public func createBranch(_ branch: Ref, at revision: Revision) async throws {
        _ = try await runner.runWrite(["branch", branch.shortName, revision.rawValue])
    }

    /// Deletes local branch `branch`. Without `force` it refuses, with `GitError.Kind.unmergedBranch`, a branch whose commits no other local or remote branch reaches; git's own `-d` only looks at the upstream or the HEAD it runs in.
    /// git refuses a branch checked out in any worktree either way.
    public func deleteBranch(_ branch: Ref, force: Bool) async throws {
        if !force, try await commitsOnlyIn(branch) > 0 {
            throw GitError(arguments: ["branch", "-d", branch.shortName], exitCode: 1, stderr: "error: the branch '\(branch.shortName)' is not fully merged")
        }
        _ = try await runner.runWrite(["branch", "-D", branch.shortName])
    }

    /// Commits reachable from `ref` and from no other local or remote branch: what deleting a branch or a tag leaves only the reflog to reach, and why deleting it asks first.
    public func commitsOnlyIn(_ ref: Ref) async throws -> Int {
        let others = (ref.kind == .branch ? ["--exclude=\(ref.shortName)"] : []) + ["--branches", "--remotes"]
        return try Self.count(in: try await runner.run(["rev-list", "--count", ref.rawValue, "--not"] + others))
    }

    /// Renames local branch `branch` to `newBranch`; its reflog, upstream and any worktree that has it checked out follow. Fails when `newBranch` exists.
    public func renameBranch(_ branch: Ref, to newBranch: Ref) async throws {
        _ = try await runner.runWrite(["branch", "-m", branch.shortName, newBranch.shortName])
    }

    /// Makes `upstream` (a remote branch such as `origin/main`) the branch that `branch` pulls from and compares with; nil removes the upstream.
    public func setUpstream(of branch: Ref, to upstream: Ref?) async throws {
        let arguments = upstream.map { ["branch", "--set-upstream-to=\($0.rawValue)", branch.shortName] } ?? ["branch", "--unset-upstream", branch.shortName]
        _ = try await runner.runWrite(arguments)
    }

}

/// A local branch and its counterparts on every remote, as "Delete everywhere" removes them.
public struct BranchDeletion: Sendable, Equatable {
    public enum Place: Sendable, Hashable {
        case local(Ref)
        /// `branch` is the name on the remote (`refs/heads/…`), which differs from the local name for a tracked upstream of another name.
        case remote(Remote, branch: Ref)
    }

    public struct Target: Sendable, Equatable, Hashable {
        public let place: Place
        public let commit: ObjectName
        /// The ref has commits that no ref outside this deletion contains; afterwards only the reflog reaches them.
        public let isUnmerged: Bool

        /// The local branch, or the remote-tracking branch that stands for the remote one.
        public var ref: Ref {
            switch place {
            case .local(let branch): branch
            case .remote(let remote, let branch): .remoteBranch(branch.shortName, on: remote)
            }
        }

        public var isRemote: Bool { if case .remote = place { true } else { false } }

        /// The command that deletes it; the merge check of a local branch ran before.
        public var commandLine: String {
            switch place {
            case .local(let branch): "git branch -D \(branch.shortName)"
            case .remote(let remote, let branch): PushVariant.delete(branch, remote: remote).commandLine
            }
        }
    }

    public let branch: Ref
    public let targets: [Target]
}

extension Repository {
    /// Local branch `branch` with every remote branch of the same name and its upstream, each with whether it holds commits that only the deleted refs contain.
    public func branchDeletion(of branch: Ref) async throws -> BranchDeletion {
        let name = branch.shortName
        let local = try await runner.run(["for-each-ref", "--format=%(objectname)%00%(upstream:remotename)%00%(upstream:remoteref)", branch.rawValue]).stdoutString.trimmingCharacters(in: .newlines)
        let remoteNames = try await remotes()
        var places: [(BranchDeletion.Place, ObjectName)] = []
        if !local.isEmpty {
            let fields = local.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            places.append((.local(branch), ObjectName(fields[0])))
            if fields.count == 3, !fields[1].isEmpty, fields[2].hasPrefix("refs/heads/") {
                let remote = Remote(fields[1])
                let upstream = Ref(parsed: fields[2])
                if let sha = try? await commit(of: Ref.remoteBranch(upstream.shortName, on: remote).revision) { places.append((.remote(remote, branch: upstream), sha)) }
            }
        }
        for remote in remoteNames where !places.contains(where: { $0.0 == .remote(remote, branch: branch) }) {
            if let sha = try? await commit(of: Ref.remoteBranch(name, on: remote).revision) { places.append((.remote(remote, branch: branch), sha)) }
        }
        // Commits count as merged when a branch that stays reaches them. A remote's HEAD only points to one of its branches, which may be one of the deleted.
        let remoteBranches = places.compactMap { place, _ in if case .remote(let remote, let branch) = place { Ref.remoteBranch(branch.shortName, on: remote) } else { nil } }
        let exclusion = ["--exclude=\(name)", "--branches", "--exclude=*/HEAD"] + remoteBranches.map { "--exclude=\($0.shortName)" } + ["--remotes"]
        var targets: [BranchDeletion.Target] = []
        for (place, sha) in places {
            let count = try Self.count(in: try await runner.run(["rev-list", "--count", sha.rawValue, "--not"] + exclusion))
            targets.append(BranchDeletion.Target(place: place, commit: sha, isUnmerged: count > 0))
        }
        return BranchDeletion(branch: branch, targets: targets)
    }

    /// Deletes `targets`: the local branch first, then each remote branch with its own push. A remote that fails does not stop the others; the first failure is thrown at the end.
    public func delete(_ targets: [BranchDeletion.Target]) async throws {
        var failure: Error?
        for target in targets {
            do {
                switch target.place {
                case .local(let branch):
                    // The sheet asked with every target's merge state, so the branch goes whatever the check says now.
                    try await deleteBranch(branch, force: true)
                case .remote(let remote, let branch):
                    try await push(.delete(branch, remote: remote))
                }
            } catch {
                if case .local = target.place { throw error }
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }
}
