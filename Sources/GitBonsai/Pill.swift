import Foundation
import GitEngine

/// A name drawn as a pill inside localized UI copy: `"Rebase \(branch.pill) onto \(target.pill)"`.
/// Interpolated into a `LocalizedStringResource` it is an ordinary `%@` argument for the String Catalog, so a translation may move it; `RefString` finds its mark again and draws the pill.
/// Pills belong in a `LocalizedStringResource` that is shown through `RefString`; in a plain `String(localized:)` the mark would show up as stray characters, which `LocalizationTests` catches.
struct Pill: Equatable, CustomLocalizedStringResourceConvertible, PillConvertible {
    let text: String
    let kind: RefKind

    init(text: String, kind: RefKind) {
        self.text = text
        self.kind = kind
    }

    static func branch(_ branch: Ref) -> Pill { Pill(text: branch.shortName, kind: .branch) }
    static func remoteBranch(_ branch: Ref) -> Pill { Pill(text: branch.shortName, kind: .remoteBranch) }
    static func tag(_ tag: Ref) -> Pill { Pill(text: tag.shortName, kind: .tag) }
    /// A commit git named abbreviated in its own output, such as a todo line or a "could not apply" message.
    static func abbreviatedCommit(_ name: String) -> Pill { Pill(text: String(name.prefix(ObjectName.shortLength)), kind: .commit) }
    static func path(_ path: String) -> Pill { Pill(text: path, kind: .path) }
    /// A worktree by its folder name; the main worktree keeps its own glyph.
    static func worktree(_ folder: String, isMain: Bool = false) -> Pill { Pill(text: folder, kind: isMain ? .mainWorktree : .worktree) }
    static func stash(_ name: String) -> Pill { Pill(text: name, kind: .stash) }

    /// Several paths as one argument, each its own pill, one per line or separated by `separator`.
    static func paths(_ paths: [String], separator: String) -> String {
        paths.map { path($0).marked }.joined(separator: separator)
    }

    static let start: Character = "\u{E000}"
    static let end: Character = "\u{E001}"

    /// The pill as marked text, to join several names into one argument or to hand to `RefString(marked:)`.
    var marked: String { "\(Self.start)\(kind.rawValue)\(text)\(Self.end)" }

    /// The mark looked up nowhere: no table has it as a key, so it resolves to itself.
    var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: marked) }

    var pill: Pill { self }
}

/// Anything the app names in its text and draws as a pill: refs, commits, remotes, worktrees, stashes.
protocol PillConvertible {
    var pill: Pill { get }
}

extension Ref: PillConvertible {
    /// A local branch, remote branch or tag with the pill its kind takes.
    var pill: Pill {
        switch kind {
        case .remoteTrackingBranch: .remoteBranch(self)
        case .tag: .tag(self)
        case .branch, .other: .branch(self)
        }
    }
}


extension ObjectName: PillConvertible {
    /// A commit is always named by its short SHA.
    var pill: Pill { Pill(text: short, kind: .commit) }
}

extension Remote: PillConvertible {
    var pill: Pill { Pill(text: name, kind: .remote) }
}

extension Worktree: PillConvertible {
    var pill: Pill { .worktree(path.name, isMain: isMain) }
}

extension StashEntry: PillConvertible {
    var pill: Pill { .stash(selector) }
}
