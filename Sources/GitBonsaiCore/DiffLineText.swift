import Foundation
import GitEngine

package enum DiffLineText {
    /// A stretch of a line's text, in UTF-16 columns, with the caller's style.
    package struct StyledRange: Sendable, Hashable {
        package let range: Range<Int>
        package let style: Int

        init(range: Range<Int>, style: Int) {
            self.range = range
            self.style = style
        }
    }
}

/// The changed part of a removed line and the added line paired with it, for intraline highlighting.
package struct IntralineChange: Sendable, Hashable {
    /// The UTF-16 columns between the common prefix and suffix of both texts; nil when the texts are equal or share nothing.
    package let range: Range<Int>?
}

package enum IntralineDiff {
    /// Pairs each block of removed lines with the added lines right after it, line by line in order, and returns the change of every paired line by its index in `lines`.
    /// Only common prefix and suffix are compared, which is linear in the line length and enough to point at a single changed character.
    package static func changes(in lines: [DiffLine]) -> [Int: IntralineChange] {
        var result: [Int: IntralineChange] = [:]
        for range in ChangedRange.ranges(in: lines) {
            for (removed, added) in zip(range.removed, range.added) {
                let old = lines[removed]
                let new = lines[added]
                let (oldRange, newRange) = changedRanges(Array(old.text.utf16), Array(new.text.utf16))
                result[removed] = IntralineChange(range: oldRange)
                result[added] = IntralineChange(range: newRange)
            }
        }
        return result
    }

    private static func changedRanges(_ old: [UInt16], _ new: [UInt16]) -> (Range<Int>?, Range<Int>?) {
        guard old != new else { return (nil, nil) }
        let shorter = min(old.count, new.count)
        var prefix = 0
        while prefix < shorter, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < shorter - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        // Two characters can share half of their surrogate pairs.
        if prefix > 0, UTF16.isLeadSurrogate(old[prefix - 1]) { prefix -= 1 }
        if suffix > 0, UTF16.isTrailSurrogate(old[old.count - suffix]) { suffix -= 1 }
        // Lines with nothing in common are simply replaced; marking all of them adds nothing.
        guard prefix + suffix > 0 else { return (nil, nil) }
        let oldRange = prefix..<(old.count - suffix)
        let newRange = prefix..<(new.count - suffix)
        return (oldRange.isEmpty ? nil : oldRange, newRange.isEmpty ? nil : newRange)
    }
}

package enum LineEnding: String, Sendable, Hashable {
    case lf = "LF"
    case crlf = "CRLF"
}

extension FileDiff {
    /// Every line of the file changed only its line ending, as after a conversion between LF and CR LF; one notice says so instead of a marker on each line.
    package var lineEndingConversion: (from: LineEnding, to: LineEnding)? {
        let lines = hunks.flatMap(\.lines)
        // A last line without a newline has no ending to convert and stays context.
        guard lines.allSatisfy({ $0.kind != .context || $0.missingNewline }) else { return nil }
        let removed = lines.filter { $0.kind == .removed }
        let added = lines.filter { $0.kind == .added }
        guard !removed.isEmpty, removed.count == added.count else { return nil }
        guard let oldEnding = removed.first?.carriageReturn, let newEnding = added.first?.carriageReturn, oldEnding != newEnding else { return nil }
        let uniform = zip(removed, added).allSatisfy { old, new in
            let lastLine = old.missingNewline || new.missingNewline
            return old.text == new.text && (lastLine || (old.carriageReturn == oldEnding && new.carriageReturn == newEnding))
        }
        guard uniform else { return nil }
        return (oldEnding ? .crlf : .lf, newEnding ? .crlf : .lf)
    }
}
