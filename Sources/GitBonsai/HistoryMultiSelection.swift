import GitBonsaiCore
import AppKit

/// What a ⌘- or ⇧-click, or ⇧ with an arrow key, makes of the history selection. ⌘ adds a row or takes it out, ⇧ selects every row from the anchor to it.
/// The working directory pairs with exactly one commit, which then compares with the working tree; it stays out of a larger selection. The last selected row cannot be taken out.
struct HistoryMultiSelection {
    /// Where a ⇧-click range starts: the row clicked last without ⇧.
    var anchor: Int?

    /// The new selection, or nil when the click leaves it as it is.
    mutating func rows(afterClickOn row: Int, flags: NSEvent.ModifierFlags, selected: IndexSet, lastSelected: Int, wipRow: Int?) -> IndexSet? {
        var rows = selected
        let start = anchor ?? lastSelected
        if flags.contains(.shift), start >= 0 {
            rows = IndexSet(integersIn: min(start, row)...max(start, row))
        } else if rows.contains(row) {
            guard rows.count > 1 else { return nil }
            rows.remove(row)
        } else {
            rows.insert(row)
        }
        rows = Self.pairing(rows, wipRow: wipRow)
        guard !rows.isEmpty else { return nil }
        if flags.contains(.shift) { anchor = start } else if rows.contains(row) { anchor = row }
        return rows
    }

    /// The rows without the working directory once they hold more than it and one commit.
    static func pairing(_ rows: IndexSet, wipRow: Int?) -> IndexSet {
        guard rows.count > 2, let wipRow else { return rows }
        return rows.subtracting([wipRow])
    }
}
