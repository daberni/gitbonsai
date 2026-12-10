import Foundation

/// What a name inside running text stands for; it picks the inline pill's glyph and colour. The raw value is its code inside a pill's mark.
enum RefKind: Character {
    case branch = "b", remoteBranch = "r", remote = "o", tag = "t", commit = "c", path = "p", worktree = "w", mainWorktree = "m", stash = "s"
}

/// UI copy in the app's language with its names marked as pills: `RefText` draws every name as an inline pill; `plain` is the same sentence as bare text.
/// It keeps the marked text as localization produced it, so passing it into another localized sentence costs nothing; the names are found only when it is drawn.
struct RefString: Equatable, CustomStringConvertible {
    enum Part: Equatable {
        case text(String)
        case name(String, RefKind)
    }

    /// The sentence with its names marked, to pass on as an argument of another localized text.
    let marked: String

    init(_ resource: LocalizedStringResource) { marked = String(localized: resource) }

    /// One name as a pill.
    init(_ name: some PillConvertible) { marked = name.pill.marked }

    /// Several names, each its own pill, joined by `separator`, such as the names a confirmation lists.
    init(names: [any PillConvertible], separator: String = " ") { marked = names.map(\.pill.marked).joined(separator: separator) }

    /// Text shown as it is, such as git's output or a commit subject; pill marks in it are dropped, so it never draws a pill.
    init(verbatim text: String) { marked = text.filter { $0 != Pill.start && $0 != Pill.end } }

    init(marked: String) { self.marked = marked }

    /// The text and names in order, for drawing.
    var parts: [Part] {
        var parts: [Part] = []
        var rest = Substring(marked)
        while let start = rest.firstIndex(of: Pill.start) {
            if start > rest.startIndex { parts.append(.text(String(rest[..<start]))) }
            let afterStart = rest.index(after: start)
            guard afterStart < rest.endIndex, let kind = RefKind(rawValue: rest[afterStart]), let end = rest[afterStart...].firstIndex(of: Pill.end) else {
                parts.append(.text(String(rest[start...])))
                return parts
            }
            parts.append(.name(String(rest[rest.index(after: afterStart)..<end]), kind))
            rest = rest[rest.index(after: end)...]
        }
        if !rest.isEmpty { parts.append(.text(String(rest))) }
        return parts
    }

    /// The sentence without pills, for tooltips, accessibility and logs.
    var plain: String {
        parts.map { part in
            switch part {
            case .text(let text): text
            case .name(let name, _): name
            }
        }.joined()
    }

    /// Interpolated into a plain string, it reads as the plain sentence.
    var description: String { plain }

    var containsNames: Bool { marked.contains(Pill.start) }
}
