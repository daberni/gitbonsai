import Foundation
import GitEngine
import Hosting

/// Links to a commit's or a branch's page on the hosting service of a remote.
@MainActor
package final class RemoteLinkUseCase {
    private let context: RepositoryContext

    package init(context: RepositoryContext) {
        self.context = context
    }

    /// A page on a hosting service, with the service it is on for the entry's title.
    package struct Link: Equatable, Sendable {
        package let service: HostingService
        package let url: URL
    }

    // MARK: Branches

    /// The page of a remote-tracking branch, or of a local branch's upstream, on its remote's service; nil without one on a supported service.
    package func branchLink(for ref: Ref) -> Link? {
        Self.branchLink(for: ref, in: context.state.snapshot)
    }

    nonisolated package static func branchLink(for ref: Ref, in snapshot: RepositorySnapshot) -> Link? {
        let remote: Remote
        let branch: Ref
        if let tracking = snapshot.refs.remoteTrackingBranch(ref) {
            guard tracking.symref == nil else { return nil }
            remote = tracking.remote
            branch = tracking.branchOnRemote
        } else if let upstream = snapshot.refs.branch(ref)?.upstream {
            remote = upstream.remote
            branch = upstream.branch
        } else {
            return nil
        }
        return hostedRepository(of: remote, in: snapshot).map { Link(service: $0.host, url: $0.branchURL(branch.shortName)) }
    }

    // MARK: Commits

    /// A commit's page on one remote, named for a submenu.
    package struct CommitLink: Equatable, Sendable {
        package let remote: Remote
        package let link: Link
    }

    /// The service a commit link would open on, for the entries' titles; nil hides them.
    package var commitService: HostingService? {
        Self.commitCandidates(in: context.state.snapshot, upstream: upstreamRemote).first?.repository.host
    }

    /// The commit's page on every remote on a supported service whose remote-tracking branches contain it, preferred remote first; empty when none has it yet.
    package func commitLinks(for commit: ObjectName) -> [CommitLink] {
        let snapshot = context.state.snapshot
        let descendants = context.state.history.descendants(of: commit)
        let containing = Set(snapshot.refs.remoteTrackingBranches.filter { $0.symref == nil && descendants.contains($0.commit) }.map(\.remote))
        return Self.commitLinks(for: commit, candidates: Self.commitCandidates(in: snapshot, upstream: upstreamRemote), containing: containing)
    }

    private var upstreamRemote: Remote? { context.state.currentBranchState?.upstream?.remote }

    package struct Candidate: Equatable, Sendable {
        package let remote: Remote
        package let repository: HostedRepository
    }

    /// The remotes on a supported service: the current branch's upstream remote first, then `origin`, then the others by name.
    nonisolated package static func commitCandidates(in snapshot: RepositorySnapshot, upstream: Remote?) -> [Candidate] {
        let ordered = snapshot.remotes.sorted { rank($0, upstream: upstream) < rank($1, upstream: upstream) }
        return ordered.compactMap { remote in hostedRepository(of: remote, in: snapshot).map { Candidate(remote: remote, repository: $0) } }
    }

    nonisolated package static func commitLinks(for commit: ObjectName, candidates: [Candidate], containing: Set<Remote>) -> [CommitLink] {
        candidates.filter { containing.contains($0.remote) }.map { CommitLink(remote: $0.remote, link: Link(service: $0.repository.host, url: $0.repository.commitURL(commit.rawValue))) }
    }

    nonisolated private static func rank(_ remote: Remote, upstream: Remote?) -> (Int, String) {
        if remote == upstream { return (0, remote.name) }
        if remote.name == "origin" { return (1, remote.name) }
        return (2, remote.name)
    }

    nonisolated private static func hostedRepository(of remote: Remote, in snapshot: RepositorySnapshot) -> HostedRepository? {
        (snapshot.remotes.first { $0 == remote }?.url ?? remote.url).flatMap(HostedRepository.init(remoteURL:))
    }
}
