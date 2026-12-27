import Foundation
import GitEngine
import System

@MainActor
package protocol IgnoreFilesDelegate: FileChangesDelegate {
    func ignoreFilesDidFail(_ failure: ActionRunner.Failure)
}

/// Adds untracked files to the root `.gitignore`. The change shows in the file list like any other edit of that file and is taken back there.
@MainActor
package final class IgnoreFilesUseCase {
    package weak var delegate: (any IgnoreFilesDelegate)?
    private let context: RepositoryContext

    package init(context: RepositoryContext) {
        self.context = context
    }

    /// The ways to ignore `files`, each with the rules it writes: the files themselves, their extension and the deepest folder around them, the latter two only when all files share one.
    /// For a folder row of the file tree that folder is the row's own.
    package func choices(for files: [FileSelection]) -> [[IgnoreRule]] {
        let extensions = Set(files.map { FilePath($0.path).extension })
        let sharedExtension = extensions.count == 1 ? extensions.first ?? nil : nil
        return [
            files.map { .file($0.path) },
            sharedExtension.map { [.fileExtension($0)] } ?? [],
            sharedFolder(of: files).map { [.folder($0)] } ?? [],
        ].filter { !$0.isEmpty }
    }

    /// With a trailing slash; nil when only the root holds them all.
    private func sharedFolder(of files: [FileSelection]) -> String? {
        let directories = files.map(\.directory)
        guard let first = directories.first else { return nil }
        let prefix = directories.dropFirst().reduce(first) { $0.commonPrefix(with: $1, options: .literal) }
        // The common text of "out/" and "output/" is no folder; it ends at the last slash.
        return prefix.lastIndex(of: "/").map { String(prefix[...$0]) }
    }

    package func ignore(_ rules: [IgnoreRule]) {
        let note = ".gitignore: " + rules.map(\.pattern).joined(separator: " ")
        context.runner.run(failed: { self.delegate?.ignoreFilesDidFail($0) }, note: note, then: { self.delegate?.filesDidChange() }, finished: { self.delegate?.useCaseDidFinish($0) }) { try $0.ignore(rules) }
    }
}
