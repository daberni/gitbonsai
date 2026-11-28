import Foundation
import Synchronization

extension Repository {
    /// The commit as a mail-formatted patch that `git am` applies. Merge commits have no patch of their own and yield empty data.
    public func patch(of commit: ObjectName) async throws -> Data {
        try await runner.run(["format-patch", "-1", "--stdout"] + MachineDiff.patchPrefixes + [commit.rawValue]).stdout
    }
}
