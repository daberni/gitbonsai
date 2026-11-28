import Foundation

extension Repository {
    /// Creates `tag` at `revision`. A message makes it an annotated tag carrying tagger and date. Fails when the tag exists.
    public func createTag(_ tag: Ref, at revision: Revision, message: String? = nil) async throws {
        if let message {
            _ = try await runner.runWrite(["tag", "-a", tag.shortName, "-F", "-", revision.rawValue], stdin: Data(message.utf8))
        } else {
            _ = try await runner.runWrite(["tag", tag.shortName, revision.rawValue])
        }
    }

    public func deleteTag(_ tag: Ref) async throws {
        _ = try await runner.runWrite(["tag", "--delete", tag.shortName])
    }

}
