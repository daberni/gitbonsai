import Foundation

/// A local branch and its counterparts on every remote, as "Delete everywhere" removes them.
public struct BranchDeletion: Sendable, Equatable {
    public enum Place: Sendable, Hashable {
        case local(RefName)
        /// `branch` is the name on the remote (`refs/heads/…`), which differs from the local name for a tracked upstream of another name.
        case remote(RemoteName, branch: RefName)
    }

    public struct Target: Sendable, Equatable, Hashable {
        public let place: Place
        public let commit: ObjectID
        /// The ref has commits that no ref outside this deletion contains; afterwards only the reflog reaches them.
        public let isUnmerged: Bool

        /// The local branch, or the remote-tracking branch that stands for the remote one.
        public var ref: RefName {
            switch place {
            case .local(let branch): branch
            case .remote(let remote, let branch): .remoteBranch(branch.shortName, on: remote)
            }
        }

        public var isRemote: Bool { if case .remote = place { true } else { false } }

        /// The command that deletes it: `-d` for a local branch whose commits stay reachable, `-D` otherwise.
        public var commandLine: String {
            switch place {
            case .local(let branch): "git branch \(isUnmerged ? "-D" : "-d") \(branch.shortName)"
            case .remote(let remote, let branch): "git push \(remote) --delete \(branch)"
            }
        }
    }

    public let branch: RefName
    public let targets: [Target]
}

extension Repository {
    /// Local branch `branch` with every remote branch of the same name and its upstream, each with whether it holds commits that only the deleted refs contain.
    public func branchDeletion(of branch: RefName) async throws -> BranchDeletion {
        let name = branch.shortName
        let local = try await runner.run(["for-each-ref", "--format=%(objectname)%00%(upstream:remotename)%00%(upstream:remoteref)", branch.rawValue]).stdoutString.trimmingCharacters(in: .newlines)
        let remoteNames = try await remotes()
        var places: [(BranchDeletion.Place, ObjectID)] = []
        if !local.isEmpty {
            let fields = local.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            places.append((.local(branch), ObjectID(fields[0])))
            if fields.count == 3, !fields[1].isEmpty, fields[2].hasPrefix("refs/heads/") {
                let remote = RemoteName(fields[1])
                let upstream = RefName(fields[2])
                if let sha = await resolveCommit(RefName.remoteBranch(upstream.shortName, on: remote).revision) { places.append((.remote(remote, branch: upstream), sha)) }
            }
        }
        for remote in remoteNames where !places.contains(where: { $0.0 == .remote(remote, branch: branch) }) {
            if let sha = await resolveCommit(RefName.remoteBranch(name, on: remote).revision) { places.append((.remote(remote, branch: branch), sha)) }
        }
        // Commits count as merged when a ref outside this deletion reaches them.
        var exclusion: [String] = []
        for case (.local(let branch), _) in places { exclusion.append("--exclude=\(branch.shortName)") }
        exclusion.append("--branches")
        for case (.remote(let remote, let branch), _) in places { exclusion.append("--exclude=\(remote)/\(branch.shortName)") }
        exclusion += ["--remotes", "--tags", "HEAD"]
        var targets: [BranchDeletion.Target] = []
        for (place, sha) in places {
            let count = try await runner.run(["rev-list", "--count", sha.rawValue, "--not"] + exclusion).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            targets.append(BranchDeletion.Target(place: place, commit: sha, isUnmerged: (Int(count) ?? 0) > 0))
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
                    do {
                        try await deleteBranch(branch, force: target.isUnmerged)
                    } catch let error as GitError where error.kind == .unmergedBranch {
                        // `-d` only looks at HEAD and the upstream; the commits are in another ref, so nothing is lost.
                        try await deleteBranch(branch, force: true)
                    }
                case .remote(let remote, let branch):
                    try await deleteRemoteBranch(branch, on: remote)
                }
            } catch {
                if case .local = target.place { throw error }
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }
}
