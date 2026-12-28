import Foundation
import GitEngine

/// Lines of a hunk that change together: removed ones and the added ones that take their place, as indices into the hunk's lines. One of both is empty where lines are only added or only removed.
package struct ChangedRange: Equatable, Sendable {
    package let removed: Range<Int>
    package let added: Range<Int>

    package static func ranges(in lines: [DiffLine]) -> [ChangedRange] {
        var ranges: [ChangedRange] = []
        var index = 0
        while index < lines.count {
            guard lines[index].kind != .context else { index += 1; continue }
            let start = index
            while index < lines.count, lines[index].kind == .removed { index += 1 }
            let middle = index
            while index < lines.count, lines[index].kind == .added { index += 1 }
            ranges.append(ChangedRange(removed: start..<middle, added: middle..<index))
        }
        return ranges
    }

    /// The lines that stand opposite the `selected` ones in the same change, paired in order as in the intraline diff. The last line of the shorter side stands for all lines the other side has more.
    package static func opposite(of selected: IndexSet, in ranges: [ChangedRange]) -> IndexSet {
        var opposite = IndexSet()
        for range in ranges {
            for (own, other) in [(range.removed, range.added), (range.added, range.removed)] {
                for index in selected.intersection(IndexSet(integersIn: own)) {
                    let place = index - own.lowerBound
                    guard place < other.count else { continue }
                    let end = index == own.upperBound - 1 ? other.upperBound : other.lowerBound + place + 1
                    opposite.insert(integersIn: (other.lowerBound + place)..<end)
                }
            }
        }
        return opposite
    }
}
