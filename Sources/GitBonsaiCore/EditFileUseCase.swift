import Foundation
import GitEngine
import TextViewerModel

/// Reads a file of the working tree for editing and saves it. The change shows in the file list like that of any other editor.
@MainActor
package struct EditFileUseCase {
    /// A file under edit, with its content as last read or saved.
    package struct File: Sendable {
        package let path: String
        package let content: EditableText
        /// The tab may show another worktree by the time the file is saved.
        fileprivate let worktree: Worktree
    }

    private let context: RepositoryContext

    package init(context: RepositoryContext) {
        self.context = context
    }

    package func open(_ path: String) async throws -> File {
        try await Self.read(path, in: context.worktree)
    }

    /// The file as it is on disk now; nil while that is what `file` holds.
    package func changed(_ file: File) async throws -> File? {
        let current = try await Self.read(file.path, in: file.worktree)
        return current.content.data == file.content.data ? nil : current
    }

    /// Writes the text and returns the file as saved; `saved` runs once the tab has read the repository again. Throws `WorkingTreeFileError.changedOnDisk` when the file is no longer what was read, unless `overwriting`.
    package func save(_ document: TextDocument, to file: File, overwriting: Bool, saved: @escaping @MainActor () -> Void) async throws -> File {
        let (path, worktree, expected) = (file.path, file.worktree, overwriting ? nil : file.content.data)
        let content = try await Task.detached { [content = file.content] in try content.replacing(with: document) }.value
        try await context.write(operation: "save \(path)") {
            try await Task.detached { try worktree.write(content.data, toFile: path, replacing: expected) }.value
        }
        Task {
            await context.refresh()
            saved()
        }
        return File(path: path, content: content, worktree: worktree)
    }

    private static func read(_ path: String, in worktree: Worktree) async throws -> File {
        try await Task.detached { File(path: path, content: try EditableText(try worktree.contents(ofFile: path)), worktree: worktree) }.value
    }
}
