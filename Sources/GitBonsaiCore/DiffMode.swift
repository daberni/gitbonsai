import Foundation

/// How a file diff is shown: the hunks with context around them, or the whole file with the changes in place.
package enum DiffMode: String, CaseIterable {
    case diff
    case file

    fileprivate static let key = "diffMode"
}

/// The options of a diff.
package struct DiffOptions: Equatable {
    /// Marks tabs and trailing spaces in changed lines, line ends with CR, a byte order mark, and names characters without a glyph such as NBSP and ZWSP.
    package var showsInvisibles = false
    /// Lines that differ only in whitespace read as unchanged. Staging and discarding leave those differences where they are.
    package var ignoresWhitespace = false

    package init(showsInvisibles: Bool = false, ignoresWhitespace: Bool = false) {
        self.showsInvisibles = showsInvisibles
        self.ignoresWhitespace = ignoresWhitespace
    }

    fileprivate static let invisiblesKey = "diffShowsInvisibles"
    fileprivate static let whitespaceKey = "diffIgnoresWhitespace"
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
            DiffOptions(showsInvisibles: defaults.bool(forKey: DiffOptions.invisiblesKey), ignoresWhitespace: defaults.bool(forKey: DiffOptions.whitespaceKey))
        }
        nonmutating set {
            defaults.set(newValue.showsInvisibles, forKey: DiffOptions.invisiblesKey)
            defaults.set(newValue.ignoresWhitespace, forKey: DiffOptions.whitespaceKey)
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
