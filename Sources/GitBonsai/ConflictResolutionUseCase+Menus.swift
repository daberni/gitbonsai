import Foundation
import GitBonsaiCore
import GitEngine

extension ConflictResolutionUseCase {
    /// `replaceable` are the files among `paths` whose text on disk may be lost: the entries that take a side, delete or restore act on them alone, while marking resolved keeps every file as it is.
    static func menuItems(for paths: [String], replaceable: [String], sides: ConflictSides, status: ConflictStatus, perform: @escaping (Resolution) -> Void) -> [MenuEntry] {
        func conflictEntry(_ title: LocalizedStringResource, _ resolution: Resolution) -> MenuEntry {
            var item = MenuEntry(title) { perform(resolution) }
            item.toolTip = resolution.command
            return item
        }

        var mark = conflictEntry(LocalizedStringResource("conflict.menu.markResolved", defaultValue: "Mark as resolved", bundle: .module), .markResolved(paths))
        guard !replaceable.isEmpty else { return [mark] }
        let choices = status.wholeFileChoices(for: replaceable)
        let hasBinary = paths.contains(where: status.binary.contains)
        var items = choices.take.map { side in
            let name = side == .ours ? sides.ours : sides.theirs
            return conflictEntry(LocalizedStringResource("conflict.menu.accept", defaultValue: "Accept \(name)", bundle: .module, comment: "Takes one side's whole file; the argument is the branch or commit it comes from."), .take(side, replaceable))
        }
        if choices.keep {
            items.append(conflictEntry(LocalizedStringResource("conflict.menu.keepFile", defaultValue: "Keep File", bundle: .module, comment: "Resolves a conflict where one side deleted the file by keeping the other side's file."), .keep(replaceable)))
        }
        items.append(conflictEntry(LocalizedStringResource("conflict.menu.deleteFile", defaultValue: "Delete File", bundle: .module, comment: "Resolves a conflict by deleting the file."), .delete(replaceable)))
        let textOnly: String? = hasBinary ? String(localized: "conflict.menu.binaryReason", defaultValue: "Binary files can only take one side or be deleted", bundle: .module) : nil
        mark.disabledReason = textOnly
        var markers = conflictEntry(LocalizedStringResource("conflict.menu.restoreMarkers", defaultValue: "Restore Conflict Markers", bundle: .module), .restoreMarkers(replaceable))
        markers.disabledReason = textOnly
        return items + [mark, markers]
    }
}
