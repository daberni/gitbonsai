import Foundation
import GitEngine

/// A name drawn as a pill inside localized UI copy: `"Rebase \(branch.pill) onto \(target.pill)"`.
/// Interpolated into a `LocalizedStringResource` it is an ordinary `%@` argument for the String Catalog, so a translation may move it; `RefString` finds its mark again and draws the pill.
/// Pills belong in a `LocalizedStringResource` that is shown through `RefString`; in a plain `String(localized:)` the mark would show up as stray characters, which `LocalizationTests` catches.
struct Pill: Equatable, CustomLocalizedStringResourceConvertible, PillConvertible {
    let text: String
    let kind: RefKind

    static func branch(_ branch: Ref) -> Pill { Pill(text: branch.shortName, kind: .branch) }
    static func remoteBranch(_ branch: Ref) -> Pill { Pill(text: branch.shortName, kind: .remoteBranch) }
    static func tag(_ tag: Ref) -> Pill { Pill(text: tag.shortName, kind: .tag) }
    /// A commit git named abbreviated in its own output, such as a todo line or a "could not apply" message.
    static func abbreviatedCommit(_ name: String) -> Pill { Pill(text: String(name.prefix(RefString.shortSHA)), kind: .commit) }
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
    var pill: Pill { .worktree((path as NSString).lastPathComponent, isMain: isMain) }
}

extension StashEntry: PillConvertible {
    var pill: Pill { .stash(selector) }
}

extension LocalizedStringResource.BundleDescription {
    /// The app's resource bundle, for `LocalizedStringResource(…, bundle: .module)`: SwiftPM's `Bundle.module` is a `Bundle`, not a `BundleDescription`.
    static var module: Self { .atURL(Bundle.module.bundleURL) }
}

extension LocalizedStringResource {
    /// The text in the app's language, with its names still marked. Every resource of the app names `bundle: .module`; with the default `.main` the lookup would find no strings when SwiftPM builds the app.
    var marked: String { String(localized: self) }

    /// The text in the app's language as plain text, names included without pills.
    var text: String { RefString(self).plain }

    /// Text that is shown as it is, such as git's output, a commit subject or text already localized and put together elsewhere.
    static func verbatim(_ text: String) -> LocalizedStringResource {
        LocalizedStringResource("common.verbatim", defaultValue: "\(text)", bundle: .module, comment: "Shown as is: git output, a commit subject or text localized elsewhere. Never translated.")
    }

    /// Text built from a `RefString`, for an API that takes a resource; its names stay pills.
    static func verbatim(_ text: RefString) -> LocalizedStringResource { verbatim(text.marked) }
}

/// The language the interface shows and the locale its dates and numbers follow.
enum AppLanguage {
    /// What the settings offer; `system` follows the order of languages in the system settings.
    enum Choice: String, CaseIterable {
        case system, de, en
    }

    /// The catalog's localization the user prefers: the system's language order, or the app's `AppleLanguages` when the settings or a launch argument chose one.
    static let code: String = Bundle.module.preferredLocalizations.first ?? "en"

    /// The user's locale (region, clock, calendar) with the interface's language, so an English interface on a German system says "5 minutes ago" and still uses the 24-hour clock.
    static let locale: Locale = {
        var components = Locale.Components(locale: .autoupdatingCurrent)
        components.languageComponents = Locale.Language.Components(languageCode: Locale.LanguageCode(code))
        return Locale(components: components)
    }()

    /// Runs this launch in `language` without storing anything. Must run before the first string is looked up.
    static func override(_ language: String) {
        UserDefaults.standard.setVolatileDomain(["AppleLanguages": [language]], forName: UserDefaults.argumentDomain)
    }
}
