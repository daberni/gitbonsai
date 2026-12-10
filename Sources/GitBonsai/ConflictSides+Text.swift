import Foundation
import GitBonsaiCore
import GitEngine

extension ConflictSides {
    var ours: String { Self.marked(ourSource) }
    var theirs: String { Self.marked(theirSource) }

    private static func marked(_ source: Source) -> String {
        switch source {
        case .ref(let ref): ref.pill.marked
        case .commit(let id): id.pill.marked
        case .abbreviatedCommit(let id): Pill.abbreviatedCommit(id).marked
        case .stash: Pill.stash("stash").marked
        case .revision(let name): name
        }
    }

    /// The badge of the header: what happened on each side.
    static func word(for kind: ConflictKind) -> String {
        switch kind {
        case .bothModified: String(localized: "conflict.kind.bothModified", defaultValue: "both modified", bundle: .module, comment: "Badge on a conflict: both sides changed the file")
        case .bothAdded: String(localized: "conflict.kind.bothAdded", defaultValue: "both added", bundle: .module, comment: "Badge on a conflict: both sides added a file at this path")
        case .bothDeleted: String(localized: "conflict.kind.bothDeleted", defaultValue: "both deleted", bundle: .module, comment: "Badge on a conflict: both sides deleted or renamed the file")
        case .addedByUs: String(localized: "conflict.kind.addedByUs", defaultValue: "added by us", bundle: .module, comment: "Badge on a conflict: only our side has the file at this path")
        case .addedByThem: String(localized: "conflict.kind.addedByThem", defaultValue: "added by them", bundle: .module, comment: "Badge on a conflict: only their side has the file at this path")
        case .deletedByUs: String(localized: "conflict.kind.deletedByUs", defaultValue: "deleted by us", bundle: .module, comment: "Badge on a conflict: our side deleted the file, theirs changed it")
        case .deletedByThem: String(localized: "conflict.kind.deletedByThem", defaultValue: "deleted by them", bundle: .module, comment: "Badge on a conflict: their side deleted the file, ours changed it")
        }
    }

    /// The sentence above the choice of a conflict that cannot be merged line by line.
    func explanation(of conflict: Conflict) -> RefString {
        // Text on both sides only gets here when it is too large to merge, which is offered like a binary.
        let resource: LocalizedStringResource = switch conflict.kind {
        case .deletedByThem: LocalizedStringResource("conflict.explain.deletedByThem", defaultValue: "\(ours) changed the file, \(theirs) deleted it.", bundle: .module)
        case .deletedByUs: LocalizedStringResource("conflict.explain.deletedByUs", defaultValue: "\(ours) deleted the file, \(theirs) changed it.", bundle: .module)
        case .addedByUs: LocalizedStringResource("conflict.explain.addedByOneSide", defaultValue: "Only \(ours) has the file at this path; \(theirs) deleted it or renamed it differently.", bundle: .module)
        case .addedByThem: LocalizedStringResource("conflict.explain.addedByOneSide", defaultValue: "Only \(theirs) has the file at this path; \(ours) deleted it or renamed it differently.", bundle: .module)
        case .bothDeleted: LocalizedStringResource("conflict.explain.bothDeleted", defaultValue: "\(ours) and \(theirs) both deleted the file or renamed it to different paths.", bundle: .module)
        case .bothModified, .bothAdded: LocalizedStringResource("conflict.explain.binary", defaultValue: "\(ours) and \(theirs) both changed this file, and it can’t be merged line by line: it is binary or too large. Take one of them as a whole.", bundle: .module)
        }
        return RefString(resource)
    }
}
