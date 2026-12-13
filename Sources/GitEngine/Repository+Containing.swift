import Foundation

extension Repository {
    /// The local and remote-tracking branches whose history contains `commit`, sorted by name. A remote's `HEAD`, an alias of one of its branches, is left out.
    public func branches(containing commit: ObjectName) async throws -> [Ref] {
        let output = try await runner.run(["for-each-ref", "--contains", commit.rawValue, "--format=%(refname)%00%(symref)", "refs/heads", "refs/remotes"]).stdoutString
        return output.split(separator: "\n").compactMap { line -> Ref? in
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false)
            guard fields.count == 2, fields[1].isEmpty else { return nil }
            return Ref(String(fields[0]))
        }.sorted()
    }
}
