import Foundation

extension Repository {
    /// Creates `tag` at `revision`. A message makes it an annotated tag carrying tagger and date. Fails when the tag exists.
    public func createTag(_ tag: RefName, at revision: Revision, message: String? = nil) async throws {
        if let message {
            _ = try await runner.runWrite(["tag", "-a", tag.shortName, "-F", "-", revision.rawValue], stdin: Data(message.utf8))
        } else {
            _ = try await runner.runWrite(["tag", tag.shortName, revision.rawValue])
        }
    }

    static let tagFormat = "--format=" + ["%(refname:strip=2)", "%(objecttype)", "%(objectname)", "%(*objectname)", "%(creatordate:unix)", "%(contents:subject)", "%(*objecttype)"].joined(separator: "%1f") + "%1e"

    /// All local tags, newest first. Tags that point at something other than a commit, such as a tree or a blob, are left out.
    public func tags() async throws -> [Tag] {
        let result = try await runner.run(["for-each-ref", "--sort=-creatordate", Self.tagFormat, "refs/tags"])
        return Self.parseTags(result.stdout)
    }

    static func parseTags(_ data: Data) -> [Tag] {
        FieldRecords.parse(data).compactMap { fields in
            guard fields.count == 7 else { return nil }
            let isAnnotated = fields[1] == "tag"
            let commitID = isAnnotated ? fields[3] : fields[2]
            // An annotated tag of a tag peels to the innermost object; anything but a commit has no place in the history.
            let type = isAnnotated ? fields[6] : fields[1]
            guard !fields[0].isEmpty, !commitID.isEmpty, type == "commit" else { return nil }
            let seconds = TimeInterval(fields[4]) ?? 0
            return Tag(ref: .tag(fields[0]), commitID: ObjectName(commitID), isAnnotated: isAnnotated, date: Date(timeIntervalSince1970: seconds), subject: fields[5])
        }
    }

    public func deleteTag(_ tag: RefName) async throws {
        _ = try await runner.runWrite(["tag", "--delete", tag.shortName])
    }

    /// `force` replaces a tag of the same name that points elsewhere on the remote.
    public func pushTag(_ tag: RefName, to remote: RemoteName, force: Bool = false) async throws {
        _ = try await runner.runWithoutIndex(["push"] + (force ? ["--force"] : []) + [remote.rawValue, tag.rawValue])
    }

    /// Deletes the tag on the remote only; the local tag stays.
    public func deleteRemoteTag(_ tag: RefName, on remote: RemoteName) async throws {
        _ = try await runner.runWithoutIndex(["push", remote.rawValue, "--delete", tag.rawValue])
    }
}
