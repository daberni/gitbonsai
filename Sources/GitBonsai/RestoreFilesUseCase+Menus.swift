import Foundation
import GitBonsaiCore
import GitEngine

extension RestoreFilesUseCase {
    func menuEntry(for files: [FileTarget], commit: Commit, disabledBecause reason: String?) -> MenuEntry {
        let paths = files.map(\.selection.path)
        let title: LocalizedStringResource
        if files.allSatisfy({ $0.state == .deleted }) {
            title = LocalizedStringResource("files.menu.restoreBefore", defaultValue: "Restore version before this Commit", bundle: .module)
        } else if files.contains(where: { $0.state == .deleted }) {
            title = LocalizedStringResource("files.menu.restoreVersions", defaultValue: "Restore selected Versions", bundle: .module)
        } else {
            title = LocalizedStringResource("files.menu.restoreFrom", defaultValue: "Restore from this Commit", bundle: .module)
        }
        return .action(title, disabledBecause: reason) { [weak self] in self?.restore(paths, of: commit) }
    }
}
