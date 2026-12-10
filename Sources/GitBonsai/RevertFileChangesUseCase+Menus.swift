import Foundation
import GitBonsaiCore
import GitEngine

extension RevertFileChangesUseCase {
    func menuEntry(for files: [FileSelection], commit: Commit, disabledBecause reason: String?) -> MenuEntry {
        let paths = files.flatMap { [$0.originalPath, $0.path].compactMap { $0 } }
        return .action(LocalizedStringResource("files.menu.revertChanges", defaultValue: "Revert changes of this Commit", bundle: .module), disabledBecause: reason) { [weak self] in self?.revertChanges(of: commit, paths: paths) }
    }
}
