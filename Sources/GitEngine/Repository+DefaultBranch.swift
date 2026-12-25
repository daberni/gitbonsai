import Foundation

/// How many commits a branch has that the repository's default branch lacks, and the reverse.
public struct DefaultBranchDistance: Equatable, Sendable {
    public let defaultBranch: Ref
    public let ahead: Int
    public let behind: Int
}

extension Repository {
    /// The branch `<remote>/HEAD` names, `origin` before other remotes, else the local `main` or `master`; nil without any of them.
    func defaultBranch() async throws -> Ref? {
        let output = try await runner.run(["for-each-ref", "--format=%(refname) %(symref)", "refs/remotes/*/HEAD", "refs/heads/main", "refs/heads/master"]).stdoutString
        let lines = output.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        let remoteHeads = lines.filter { $0.count == 2 }
        let remoteHead = remoteHeads.first { $0[0] == "refs/remotes/origin/HEAD" } ?? remoteHeads.first
        return (remoteHead ?? lines.first)?.last.map { Ref(parsed: $0) }
    }

    /// Compares one branch with the default branch; nil for the default branch itself or when there is none.
    public func distanceFromDefaultBranch(_ branch: Ref) async throws -> DefaultBranchDistance? {
        guard let base = try await defaultBranch(), base != branch else { return nil }
        let result = try await runner.run(["rev-list", "--left-right", "--count", "\(base)...\(branch)", "--"])
        let counts = result.stdoutString.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard counts.count == 2 else { return nil }
        return DefaultBranchDistance(defaultBranch: base, ahead: counts[1], behind: counts[0])
    }
}
