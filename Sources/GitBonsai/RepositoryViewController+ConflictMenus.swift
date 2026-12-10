import Foundation
import GitBonsaiCore
import GitEngine

extension RepositoryViewController {
    /// The menu of conflicted files in the file list: resolving, then opening and comparing; the file list adds its own copy, open and Trash entries.
    func conflictMenu(for paths: [String], sides: ConflictSides) -> [[MenuEntry]] {
        guard !paths.isEmpty else { return [] }
        let resolution = resolutionItems(for: paths, sides: sides)
        let inspection = conflictTools.menuItems(for: paths, sides: sides, status: conflictStatus, prompter: prompter, openConflict: { [weak self] in self?.openConflictFromMenu($0) }, openMergeTool: { [weak conflicts] path in conflicts?.openMergeTool(for: path) })
        return [resolution, inspection]
    }

    /// The menu of the Conflicts section's "Resolve all": every open conflict at once.
    func resolveAllConflictsMenu() -> [[MenuEntry]] {
        let paths = conflictStatus.openConflicts
        guard !paths.isEmpty else { return [] }
        let items = resolutionItems(for: paths, sides: viewModel.state.conflictSides)
        return [items, [conflictTools.logEntry(for: paths, prompter: prompter)]]
    }

    private func resolutionItems(for paths: [String], sides: ConflictSides) -> [MenuEntry] {
        ConflictResolutionUseCase.menuItems(for: paths, sides: sides, status: conflictStatus) { [weak self] resolution in
            guard let self else { return }
            Task {
                do {
                    try await conflictResolution.resolve(resolution)
                } catch {
                    prompter.report(error, title: LocalizedStringResource("failure.conflict.notResolved", defaultValue: "Conflict not resolved", bundle: .module))
                }
                filesDidChange()
            }
        }
    }

    private func openConflictFromMenu(_ path: String) {
        detail.files.selectedFiles = [FileSelection(path: path, originalPath: nil, source: .unstaged)]
        showConflict(path)
    }
}
