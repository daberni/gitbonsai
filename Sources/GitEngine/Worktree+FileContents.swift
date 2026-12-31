import Foundation

/// Why a file of the working tree could not be read for editing or written.
public enum WorkingTreeFileError: Error, Equatable {
    /// A symbolic link, a folder or a submodule.
    case notAFile
    /// Someone else changed or deleted the file since it was read.
    case changedOnDisk
}

/// Reading and writing a file of the working tree as it is on disk. No git command does either.
extension Worktree {
    public func contents(ofFile path: String) throws -> Data {
        let file = url(of: path)
        guard try [nil, .typeRegular].contains(Self.type(of: file)) else { throw WorkingTreeFileError.notAFile }
        return try Data(contentsOf: file)
    }

    /// Replaces the file's content as a whole, so a failed write leaves the file as it was; its permissions and extended attributes stay. `expected` is what the file held when it was read: with anything else there now nothing is written. nil writes in any case.
    public func write(_ data: Data, toFile path: String, replacing expected: Data?) throws {
        let file = url(of: path)
        let manager = FileManager.default
        let type = try Self.type(of: file)
        guard type == nil || type == .typeRegular else { throw WorkingTreeFileError.notAFile }
        if let expected {
            guard type != nil, try Data(contentsOf: file) == expected else { throw WorkingTreeFileError.changedOnDisk }
        }
        // Replacing a file needs no permission to write into it, so a read-only one is refused here.
        guard type == nil || manager.isWritableFile(atPath: file.path) else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: file.path]) }
        WriteActivity.began(self.path)
        defer { WriteActivity.ended(self.path) }
        guard type != nil else {
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            return try data.write(to: file, options: .atomic)
        }
        let folder = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: file, create: true)
        defer { try? manager.removeItem(at: folder) }
        let replacement = folder.appendingPathComponent(file.lastPathComponent)
        try data.write(to: replacement)
        _ = try manager.replaceItemAt(file, withItemAt: replacement)
    }

    /// The type of the item itself, not of what a link leads to; nil when there is none.
    private static func type(of file: URL) throws -> FileAttributeType? {
        do {
            return try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return nil
        }
    }
}
