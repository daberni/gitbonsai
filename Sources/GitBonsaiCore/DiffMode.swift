import Foundation
import GitEngine

/// How a file diff is shown: the hunks with context around them, or the whole file with the changes in place.
package enum DiffMode: String, CaseIterable {
    case diff
    case file

    static let key = "diffMode"
}

/// The options of a diff.
package struct DiffOptions: Equatable {
    /// Marks tabs and trailing spaces in changed lines, line ends with CR, a byte order mark, and names characters without a glyph such as NBSP and ZWSP.
    package var showsInvisibles = false
    /// Changed words are marked within their line instead of whole lines.
    package var wordDiff = false
    package var whitespace = DiffWhitespace()

    package init(showsInvisibles: Bool = false, wordDiff: Bool = false, whitespace: DiffWhitespace = DiffWhitespace()) {
        self.showsInvisibles = showsInvisibles
        self.wordDiff = wordDiff
        self.whitespace = whitespace
    }

    /// The diff shown is not the one git applies: hunks can be staged and discarded only without these options.
    package var changesHunks: Bool { wordDiff || whitespace.isFiltering }

    /// The same lines read again under other options; only the invisibles change no more than the drawing.
    package func readsDifferently(from other: DiffOptions) -> Bool { wordDiff != other.wordDiff || whitespace != other.whitespace }

    static let invisiblesKey = "diffShowsInvisibles"
    static let wordDiffKey = "diffWordDiff"
    static let whitespaceKey = "diffIgnoresWhitespace"
    static let blankLinesKey = "diffIgnoresBlankLines"
}

/// How one file's diff is shown: everything the controls in its header choose.
package struct DiffSettings: Equatable {
    package var mode = DiffMode.diff
    package var options = DiffOptions()
    package var imageMode = ImageDiffMode.sideBySide
}

/// The last choice made in any diff, for the files chosen next and the next launch.
@MainActor
package struct DiffPreferences {
    package let defaults: UserDefaults

    package init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    package var mode: DiffMode {
        get {
            defaults.string(forKey: DiffMode.key).flatMap(DiffMode.init) ?? .diff
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: DiffMode.key) }
    }

    package var options: DiffOptions {
        get {
            let ignoring = defaults.string(forKey: DiffOptions.whitespaceKey).flatMap(DiffWhitespace.Ignoring.init) ?? .nothing
            return DiffOptions(showsInvisibles: defaults.bool(forKey: DiffOptions.invisiblesKey), wordDiff: defaults.bool(forKey: DiffOptions.wordDiffKey), whitespace: DiffWhitespace(ignoring: ignoring, ignoresBlankLines: defaults.bool(forKey: DiffOptions.blankLinesKey)))
        }
        nonmutating set {
            defaults.set(newValue.showsInvisibles, forKey: DiffOptions.invisiblesKey)
            defaults.set(newValue.wordDiff, forKey: DiffOptions.wordDiffKey)
            defaults.set(newValue.whitespace.ignoring.rawValue, forKey: DiffOptions.whitespaceKey)
            defaults.set(newValue.whitespace.ignoresBlankLines, forKey: DiffOptions.blankLinesKey)
        }
    }

    package var imageMode: ImageDiffMode {
        get {
            defaults.string(forKey: ImageDiffMode.key).flatMap(ImageDiffMode.init) ?? .sideBySide
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: ImageDiffMode.key) }
    }

    var settings: DiffSettings { DiffSettings(mode: mode, options: options, imageMode: imageMode) }
}
